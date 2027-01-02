import AppKit
import Foundation
import Observation
@preconcurrency import WebKit

@MainActor
@Observable
public final class TabRuntimeState {
    public var title: String
    public var url: URL?
    public var isLoading: Bool = false
    public var estimatedProgress: Double = 0
    public var canGoBack: Bool = false
    public var canGoForward: Bool = false
    public var blockedCount: Int = 0
    /// True when the loaded page currently displays a visible login / password / username input form.
    public var hasLoginInput: Bool = false
    /// Non-nil when the latest main-frame navigation failed with a displayable load error (#79).
    public var loadError: TabLoadError? = nil
    /// True when this tab is currently playing audio (updated event-driven + on low-frequency samples, #82).
    public var isPlayingAudio: Bool = false
    public var isPlayingVideo = false
    /// 非表示に伴う WebKit の自動一時停止（音声なし動画の最小化など）中であることを示す (#139)。
    public var isVideoPausedByVisibility = false
    /// True when the user has muted this tab (#82).
    public var isMuted: Bool = false

    public init(title: String = "New Tab", url: URL? = nil) {
        self.title = title
        self.url = url
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

public struct PageFindResult: Equatable, Sendable {
    public let matchFound: Bool
    public let currentIndex: Int
    public let totalMatches: Int

    public init(matchFound: Bool, currentIndex: Int, totalMatches: Int) {
        self.matchFound = matchFound
        self.currentIndex = currentIndex
        self.totalMatches = totalMatches
    }
}

@MainActor
public final class ManagedWebTab: NSObject {
    public let tabID: UUID
    public let spaceID: UUID
    public let webView: WKWebView
    public let runtime: TabRuntimeState
    public let snapshotCache = BackForwardSnapshotCache(maxEntries: 8)
    let backPagePreloader = BackPagePreloader()
    internal var snapshotCaptureTask: Task<Void, Never>?
    internal var lastSnapshotCapture: (itemID: ObjectIdentifier?, urlString: String, at: ContinuousClock.Instant)?
    /// Minimum interval before re-capturing the exact same history item & URL, preventing
    /// redundant GPU readbacks across `load` -> `decidePolicyFor` -> `url KVO` -> `didFinish`.
    internal static let snapshotDedupeWindow: Duration = .milliseconds(1500)

    public var onMetadataChanged: ((UUID, String?, String?) -> Void)?
    public var onOpenNewTab: ((URL, UUID) -> Void)?
    public var onOpenBackgroundTab: ((URL, UUID) -> Void)?
    public var onDidCommitNavigation: ((UUID, URL?) -> Void)?
    public var onDidFinishLoad: ((UUID, URL?) -> Void)?
    public var onDidFailLoad: ((UUID) -> Void)?
    public var onDidFailLoadWithError: ((UUID, URL?, String) -> Void)?
    public var onInitialLoadMilestone: ((UUID, String, Int, URL?, String) -> Void)?
    internal var resourceObserver: ResourceObserver?
    internal var blockedLoads = 0
    internal var onTransportEvent: ((String, String) -> Void)?
    public var onClientError: ((UUID, URL?, String) -> Void)?
    internal var lastProcessRecovery: ContinuousClock.Instant?
    public var onWebProcessTerminated: ((UUID, URL?) -> Void)?
    public var onDownloadCreated: ((WKDownload, URL?) -> Void)?
    /// True once the tab's first navigation has settled (finished or failed) or if the tab had
    /// no initial URL. While false, `.suspend` scheduling and `_suspendPage:` are held back so
    /// initial loads cannot stall in a suspended background process.
    public internal(set) var hasSettledInitialLoad: Bool
    /// True once the post-`didFinish` SPA hydration grace window has elapsed (#70).
    /// Until then, `WKPreferences.inactiveSchedulingPolicy` remains `.throttle` even when the
    /// user configured `.suspend`, preventing WebKit from freezing client-side fetch/WebSocket
    /// hydration during brief tab switches or Display Hold.
    public internal(set) var hasCompletedHydrationGrace: Bool
    /// True once both the first navigation AND the post-`didFinish` SPA hydration grace window
    /// have completed. Until then, background throttling, animation freeze, NearSuspended
    /// assertions, and Deep Page Suspend remain deferred (#70, #90, #99).
    public var isReadyForBackgroundThrottling: Bool {
        hasSettledInitialLoad && hasCompletedHydrationGrace
    }
    public var hydrationGraceDelay: Duration = WebKitSPI.defaultDeepSuspendGraceDelay
    internal var suspendPolicyPromotionTask: Task<Void, Never>?
    internal var pendingAttachLoadFallbackTask: Task<Void, Never>?
    internal var pendingInitialURL: URL?
    internal var initialRequestURL: URL?
    /// 休止前のページの状態。最初の読み込みで一度だけ使う。
    internal var restorableState: Any?
    // 確定前に失敗したGETでは、WebViewのURLが前のページを指すことがある。
    internal var pendingMainRequest: URLRequest?
    internal var failedGET: URL?
    public internal(set) var didStartInitialLoad: Bool = false
    /// ユーザーが一度でもこのタブを前面で表示・操作したか（未操作の暖気専用タブの安全な即時凍結判定に使用、#162）。
    public internal(set) var hasBeenActivatedByUser: Bool = false
    internal var initialLoadStartedAt: ContinuousClock.Instant?
    internal var lastCommittedHost: String?
    internal var crossHostProtectionResetCount: Int = 0
    internal var reportedInitialMilestones: Set<String> = []
    internal let retryController = NavigationRetryController()
    internal var latestExperimentalSettings: ExperimentalEngineSettings
    /// 読み込み済みのページへ最後に反映した配色。
    internal var appliedColorConfig: (host: String?, config: DarkModeSiteConfig)?
    /// Answers open-panel (file chooser) requests in place of an NSOpenPanel.
    /// Production leaves this nil so a real panel is presented; tests set it to
    /// observe and answer requests without UI. The handler must eventually call
    /// the completion with the chosen URLs, or nil to cancel.
    public var openPanelPresenter: (@MainActor (WKOpenPanelParameters, @escaping @MainActor @Sendable ([URL]?) -> Void) -> Void)?
    /// Injectable hook for `window.prompt()` dialogs (used by tests; production presents an NSAlert sheet, #80).
    public var jsPromptPresenter: (@MainActor (_ prompt: String, _ defaultText: String?, _ host: String?) async -> String?)?
    /// Injectable hook for HTTP Basic/Digest auth challenges (used by tests; production presents an NSAlert sheet, #80).
    public var httpAuthPresenter: (@MainActor (_ host: String, _ realm: String?, _ previousFailureCount: Int) async -> HTTPAuthCredentials?)?
    public var onFaviconChanged: ((UUID, String) -> Void)?
    internal var videoMeasurement: VideoMeasurement?
    internal var onVideoMeasurement: (() -> Void)?
    internal var onBackgroundVideoRemoved: (() -> Void)?
    public var onAudioPlaybackStateChanged: ((UUID, Bool) -> Void)?
    public var onWebAuthnCreate: ((WebAuthnCreateRequest) -> Void)?
    public var onWebAuthnGet: ((WebAuthnGetRequest) -> Void)?
    public var onCredentialsSubmitted: ((String, String, String, String, String) -> Void)?

    internal var observations: [NSKeyValueObservation] = []
    /// Active child popup windows opened via `window.open(...)` (e.g. Google Sign-In / OAuth popups, #68).
    public internal(set) var openPopups: [PopupWebViewController] = []
    /// Headless staging WebViews capturing URLs from `window.open('', '_blank')` + `location = ...` on Cmd/middle-click.
    internal var pendingBackgroundTabCaptures: [BackgroundTabRedirectCapture] = []
    /// 返答待ちのパスキー依頼。返答は依頼元の窓へ、接続元が変わっていないときだけ返す (#179)。
    internal var webAuthnSources: [String: WebAuthnRequestSource] = [:]
    /// Controls whether child popups order their `NSWindow` to the front; tests set `false` to avoid stealing focus.
    public var presentPopupsVisibly: Bool = true
    nonisolated(unsafe) internal var powerStateObserver: NSObjectProtocol?
    /// Per-tab random token for `.page` <-> `.defaultClient` CustomEvent channels
    /// so zero `window.webkit.messageHandlers` or `window.__arch*` globals are ever exposed to websites.
    internal let bridgeChannelToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    /// Gemini WebChannel (`geminiweb-pa.clients6.google.com`) を `NWLoader` (`usesClassicLoadingMode = false`) で
    /// ストリーミング中継するためのタブ単位ブリッジ (#110)。
    internal var geminiWebChannelBridge: GeminiWebChannelBridge?

    public convenience init(
        tab: BrowserTab,
        space: Space,
        profileID: UUID? = nil,
        contentRuleLists: [WKContentRuleList],
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        experimentalSettings: ExperimentalEngineSettings = ExperimentalEngineSettings(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        let config = TabEngineConfiguration(
            contentRuleLists: contentRuleLists,
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlock,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: useOverlayScrollbars,
            webFontConfig: webFontConfig,
            experimentalSettings: experimentalSettings,
            bitwardenSettings: bitwardenSettings
        )
        self.init(tab: tab, space: space, profileID: profileID, configuration: config, scriptTemplates: nil)
    }

    public init(
        tab: BrowserTab,
        space: Space,
        profileID: UUID? = nil,
        configuration engineConfig: TabEngineConfiguration,
        scriptTemplates: TabUserScriptTemplateCache? = nil,
        autoStartLoad: Bool = true
    ) {
        self.tabID = tab.id
        self.spaceID = space.id
        self.runtime = TabRuntimeState(title: tab.title, url: tab.url)
        let initialSettled = (tab.url == nil)
        self.hasSettledInitialLoad = initialSettled
        self.hasCompletedHydrationGrace = initialSettled || !Self.requiresHydrationGrace(for: engineConfig.experimentalSettings)
        self.pendingInitialURL = tab.url
        self.initialRequestURL = tab.url
        self.latestExperimentalSettings = engineConfig.experimentalSettings

        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID ?? space.profileID)
        config.applicationNameForUserAgent = "Version/\(MediaCompatibility.safariVersionString) Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        WebKitSPI.applyConfiguration(
            config,
            settings: engineConfig.experimentalSettings,
            isInitialLoadSettled: initialSettled
        )

        let controller = WKUserContentController()
        for contentRuleList in engineConfig.contentRuleLists {
            controller.add(contentRuleList)
        }
        config.userContentController = controller

        WebKitSPI.registerDefaultTextSubstitutionPreferences()
        let archWebView = ArchWebView(frame: .zero, configuration: config)
        WebKitSPI.disableAutomaticTextSubstitutions(on: archWebView)
        self.webView = archWebView
        // Rely on `config.applicationNameForUserAgent` (native WebKit Safari UA) instead of overriding
        // `customUserAgent` so HTTP headers, navigator.userAgent, and workers match real macOS Safari 100%.
        self.webView.allowsBackForwardNavigationGestures = true
        self.webView.allowsMagnification = true
        self.webView.isInspectable = engineConfig.experimentalSettings.enableWebInspector
        // Keep WKWebView opaque (drawsBackground = true) so WindowServer can occlusion-cull
        // behind the web viewport instead of alpha-blending the entire screen every frame.
        self.webView.underPageBackgroundColor = .windowBackgroundColor
        let pageColor = engineConfig.darkModeSettings.effectiveConfig(forHost: URLResolver.host(for: tab.url))
        let systemIsDark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if tab.url != nil, pageColor.activation.usesDarkColors(systemIsDark: systemIsDark) == true {
            archWebView.loadingBackdrop = DarkModeEngine.darkBackdrop
        }

        super.init()

        archWebView.swipeSnapshotProvider = { [weak self] direction in
            self?.cachedSwipeSnapshot(for: direction)
        }
        archWebView.cachedSnapshot = { [weak self] item in
            self?.snapshotCache.image(forItemID: ObjectIdentifier(item), urlString: item.url.absoluteString)
        }
        archWebView.storeSnapshot = { [weak self] image, item in
            self?.snapshotCache.store(image: image, forItemID: ObjectIdentifier(item), urlString: item.url.absoluteString)
        }
        archWebView.snapSwipe.navigate = { [weak self] direction in
            direction == .back ? self?.goBack() : self?.goForward()
        }
        archWebView.onBecameVisibleInWindow = { [weak self] in
            self?.resumeMutedAutoplayVideosIfNeeded()
            self?.restoreCaretAndInputReadinessIfNeeded()
            self?.scheduleSettledSnapshotCapture()
        }
        archWebView.onDidMoveToWindow = { [weak self] window in
            guard window != nil else { return }
            self?.startInitialLoadIfNeeded()
        }

        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self

        // Register ALL script message handlers exclusively in `WKContentWorld.defaultClient`
        // so `window.webkit` stays strictly `undefined` in `.page` (matching real Safari and
        // preventing Google Sign-In / OAuth "This browser or app may not be secure" errors).
        let weakHandler = WeakScriptMessageHandler(self)
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archAdBlock")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archFavicon")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archMedia")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archWebAuthn")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archAutofill")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archDiag")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archNWStream")
        controller.addScriptMessageHandler(
            StylesheetLoader.shared, contentWorld: .defaultClient, name: PageColorScript.stylesheetHandlerName)
        controller.addScriptMessageHandler(PageColorFrames.shared, contentWorld: .defaultClient, name: PageColorFrames.handlerName)

        let nwBridge = GeminiWebChannelBridge(webView: archWebView)
        nwBridge.onDiagnosticEvent = { [weak self] detail in
            self?.onTransportEvent?("responseTiming", detail)
        }
        self.geminiWebChannelBridge = nwBridge

        updateUserScripts(configuration: engineConfig, scriptTemplates: scriptTemplates)

        setupObservations()
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            MainActor.assumeIsolated {
                self?.applyLowPowerVideoMode(enabled)
            }
        }

        if autoStartLoad {
            startInitialLoadIfNeeded()
        }
    }

    /// Starts loading the tab's initial URL once (called after callbacks are wired by `BrowserStore`).
    public func startInitialLoadIfNeeded() {
        pendingAttachLoadFallbackTask?.cancel()
        pendingAttachLoadFallbackTask = nil
        guard !didStartInitialLoad, let initialURL = pendingInitialURL else { return }
        didStartInitialLoad = true
        pendingInitialURL = nil
        initialLoadStartedAt = ContinuousClock.now
        if let state = restorableState {
            restorableState = nil
            // 休止前の履歴とスクロール位置ごと開き直す。戻せなければ通常どおり読み込む。
            WebKitSPI.performSafely("restorePageState") { webView.interactionState = state }
            if webView.backForwardList.currentItem != nil { return }
        }
        self.webView.load(URLRequest(url: initialURL))
    }

    /// 別の URL へ移るときに、待たせていた最初の読み込みを取り消す。後から走ると新しいページを上書きするため。
    internal func cancelPendingInitialLoad() {
        pendingAttachLoadFallbackTask?.cancel()
        pendingAttachLoadFallbackTask = nil
        pendingInitialURL = nil
        restorableState = nil
        didStartInitialLoad = true
    }

    internal func capturePageState() -> (state: Any, urlString: String)? {
        guard let url = webView.url, Self.isWebNavigationURL(url), webView.backForwardList.currentItem != nil else { return nil }
        var state: Any?
        WebKitSPI.performSafely("capturePageState") { state = webView.interactionState }
        return state.map { ($0, url.absoluteString) }
    }

    /// Defers the initial `webView.load()` until the `WKWebView` is attached to an `NSWindow`
    /// (usually the next SwiftUI frame, ~8–16ms) so WebKit boots the WebContent process with
    /// foreground window visibility and real viewport dimensions instead of `window == nil` /
    /// `0×0` background priority (#99). Falls back after `fallbackDelay` so loads never stall.
    public func scheduleInitialLoadOnWindowAttach(fallbackDelay: Duration = .milliseconds(80)) {
        guard !didStartInitialLoad, pendingInitialURL != nil else { return }
        if webView.window != nil {
            startInitialLoadIfNeeded()
            return
        }
        pendingAttachLoadFallbackTask?.cancel()
        pendingAttachLoadFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: fallbackDelay)
            guard !Task.isCancelled, let self else { return }
            self.pendingAttachLoadFallbackTask = nil
            self.startInitialLoadIfNeeded()
        }
    }

    internal static func requiresHydrationGrace(for settings: ExperimentalEngineSettings) -> Bool {
        settings.inactiveSchedulingPolicy != .none
            || (settings.masterSPIEnabled && (
                settings.enableNearSuspendedAssertions
                || settings.enableEscalatingTimerThrottling
                || settings.enableDeepPageSuspend
                || settings.enableBackgroundAnimationFreeze
            ))
    }

    internal func recordInitialLoadMilestone(_ milestone: String, url: URL?, extra: String = "") {
        guard !hasSettledInitialLoad || milestone == "didFinish",
              reportedInitialMilestones.insert(milestone).inserted else {
            return
        }
        let elapsedMs: Int
        if let started = initialLoadStartedAt {
            let dur = ContinuousClock.now - started
            let comps = dur.components
            elapsedMs = max(0, Int(comps.seconds * 1000) + Int(comps.attoseconds / 1_000_000_000_000_000))
        } else {
            elapsedMs = 0
        }
        let inWindow = (webView.window != nil)
        let isHidden = webView.isHidden
        let detail = extra.isEmpty
            ? "inWindow=\(inWindow) hidden=\(isHidden)"
            : "inWindow=\(inWindow) hidden=\(isHidden) \(extra)"
        onInitialLoadMilestone?(tabID, milestone, elapsedMs, url ?? webView.url ?? initialRequestURL, detail)
    }

    deinit {
        observations.forEach { $0.invalidate() }
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
    }

    public func teardown() {
        removeResourceObserver()
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
            self.powerStateObserver = nil
        }
        // Check suspend state BEFORE unregistering so we never send synchronous `stopLoading()`
        // IPC to a deep-suspended WebContent process during teardown (#93).
        let wasSuspended = WebKitSPI.isSuspendedOrSuspending(webView)
        WebKitSPI.unregister(webView)
        if let window = webView.window,
           let firstResponder = window.firstResponder as? NSView,
           firstResponder === webView || firstResponder.isDescendant(of: webView) {
            window.makeFirstResponder(nil)
        }
        if !wasSuspended {
            WebKitSPI.performSafely("teardown.stopLoading") {
                webView.stopLoading()
            }
        }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archAdBlock", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archFavicon", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archMedia", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archWebAuthn", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archAutofill", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archDiag", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archNWStream", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: PageColorScript.stylesheetHandlerName, contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: PageColorFrames.handlerName, contentWorld: .defaultClient)
        geminiWebChannelBridge?.invalidate()
        geminiWebChannelBridge = nil
        retryController.cancelPendingTasks()
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = nil
        lastSnapshotCapture = nil
        pendingAttachLoadFallbackTask?.cancel()
        pendingAttachLoadFallbackTask = nil
        suspendPolicyPromotionTask?.cancel()
        suspendPolicyPromotionTask = nil
        let popups = openPopups
        openPopups.removeAll()
        for popup in popups {
            popup.close()
        }
        let captures = pendingBackgroundTabCaptures
        pendingBackgroundTabCaptures.removeAll()
        for capture in captures {
            capture.finish()
        }
        backPagePreloader.cancel()
        snapshotCache.clear()
        if let archWV = webView as? ArchWebView {
            archWV.swipeSnapshotProvider = nil
            archWV.cachedSnapshot = nil
            archWV.storeSnapshot = nil
            archWV.snapSwipe.finish()
            archWV.onBecameVisibleInWindow = nil
            archWV.onDidMoveToWindow = nil
        }
        webView.isHidden = true
        webView.removeFromSuperview()
    }
}
