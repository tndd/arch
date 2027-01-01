import AppKit
import Foundation
import Observation
@preconcurrency import WebKit

public struct TabLoadError: Equatable, Sendable {
    public let url: URL?
    public let domain: String
    public let code: Int
    public let title: String
    public let message: String
    public let technicalDetail: String
    public let iconName: String

    public init(
        url: URL?,
        domain: String,
        code: Int,
        title: String,
        message: String,
        technicalDetail: String,
        iconName: String
    ) {
        self.url = url
        self.domain = domain
        self.code = code
        self.title = title
        self.message = message
        self.technicalDetail = technicalDetail
        self.iconName = iconName
    }

    /// Converts a WebKit navigation error into a user-facing `TabLoadError`.
    /// Returns `nil` for cancelled navigations (`NSURLErrorCancelled`) and WebKit policy-change
    /// interrupts (e.g. download handoffs, `WebKitErrorDomain` code 102).
    public static func from(_ error: Error, failingURL: URL?) -> TabLoadError? {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return nil
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return nil
        }

        let resolvedURL = failingURL
            ?? (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        let host = resolvedURL?.host ?? resolvedURL?.absoluteString ?? ""
        let detail = "\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"

        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "インターネットに接続されていません",
                    message: "ネットワーク接続を確認してから、ページを再読み込みしてください。",
                    technicalDetail: detail,
                    iconName: "wifi.slash"
                )
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "サーバーが見つかりません",
                    message: host.isEmpty
                        ? "アドレスのスペルやDNS設定を確認してください。"
                        : "「\(host)」のサーバーIPアドレスが見つかりませんでした。",
                    technicalDetail: detail,
                    iconName: "network.slash"
                )
            case NSURLErrorCannotConnectToHost:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "サーバーに接続できませんでした",
                    message: host.isEmpty
                        ? "サーバーが応答していないか、接続が拒否されました。"
                        : "「\(host)」への接続が拒否されたか、応答がありませんでした。",
                    technicalDetail: detail,
                    iconName: "bolt.horizontal.circle"
                )
            case NSURLErrorTimedOut:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "接続がタイムアウトしました",
                    message: host.isEmpty
                        ? "サーバーからの応答に時間がかかりすぎています。"
                        : "「\(host)」からの応答が時間内に返ってきませんでした。",
                    technicalDetail: detail,
                    iconName: "clock.badge.exclamationmark"
                )
            case NSURLErrorNetworkConnectionLost:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "ネットワーク接続が切断されました",
                    message: "読み込みの途中で接続が切れました。再読み込みをお試しください。",
                    technicalDetail: detail,
                    iconName: "wifi.exclamationmark"
                )
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: "安全な接続を確立できません（SSL証明書エラー）",
                    message: host.isEmpty
                        ? "このサイトのセキュリティ証明書を検証できませんでした。"
                        : "「\(host)」のセキュリティ証明書が無効、または信頼されていません。",
                    technicalDetail: detail,
                    iconName: "lock.trianglebadge.exclamationmark"
                )
            default:
                break
            }
        }

        return TabLoadError(
            url: resolvedURL,
            domain: nsError.domain,
            code: nsError.code,
            title: "ページを読み込めませんでした",
            message: nsError.localizedDescription,
            technicalDetail: detail,
            iconName: "exclamationmark.triangle"
        )
    }
}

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
    private var snapshotCaptureTask: Task<Void, Never>?
    private var lastSnapshotCapture: (itemID: ObjectIdentifier?, urlString: String, at: ContinuousClock.Instant)?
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
    public private(set) var hasSettledInitialLoad: Bool
    /// True once the post-`didFinish` SPA hydration grace window has elapsed (#70).
    /// Until then, `WKPreferences.inactiveSchedulingPolicy` remains `.throttle` even when the
    /// user configured `.suspend`, preventing WebKit from freezing client-side fetch/WebSocket
    /// hydration during brief tab switches or Display Hold.
    public private(set) var hasCompletedHydrationGrace: Bool
    /// True once both the first navigation AND the post-`didFinish` SPA hydration grace window
    /// have completed. Until then, background throttling, animation freeze, NearSuspended
    /// assertions, and Deep Page Suspend remain deferred (#70, #90, #99).
    public var isReadyForBackgroundThrottling: Bool {
        hasSettledInitialLoad && hasCompletedHydrationGrace
    }
    public var hydrationGraceDelay: Duration = WebKitSPI.defaultDeepSuspendGraceDelay
    private var suspendPolicyPromotionTask: Task<Void, Never>?
    private var pendingAttachLoadFallbackTask: Task<Void, Never>?
    private var pendingInitialURL: URL?
    internal var initialRequestURL: URL?
    public private(set) var didStartInitialLoad: Bool = false
    /// ユーザーが一度でもこのタブを前面で表示・操作したか（未操作の暖気専用タブの安全な即時凍結判定に使用、#162）。
    public private(set) var hasBeenActivatedByUser: Bool = false
    internal var initialLoadStartedAt: ContinuousClock.Instant?
    internal var lastCommittedHost: String?
    internal var crossHostProtectionResetCount: Int = 0
    internal var reportedInitialMilestones: Set<String> = []
    internal let retryController = NavigationRetryController()
    internal private(set) var latestExperimentalSettings: ExperimentalEngineSettings
    /// 読み込み済みのページへ最後に反映した配色。
    private var appliedColorConfig: (host: String?, config: DarkModeSiteConfig)?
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
    nonisolated(unsafe) private var powerStateObserver: NSObjectProtocol?
    /// Per-tab random token for `.page` <-> `.defaultClient` CustomEvent channels
    /// so zero `window.webkit.messageHandlers` or `window.__arch*` globals are ever exposed to websites.
    private let bridgeChannelToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")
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
        archWebView.onBecameVisibleInWindow = { [weak self] in
            self?.resumeMutedAutoplayVideosIfNeeded()
            self?.restoreCaretAndInputReadinessIfNeeded()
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
        self.webView.load(URLRequest(url: initialURL))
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

    private static func requiresHydrationGrace(for settings: ExperimentalEngineSettings) -> Bool {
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
        snapshotCache.clear()
        if let archWV = webView as? ArchWebView {
            archWV.swipeSnapshotProvider = nil
            archWV.onBecameVisibleInWindow = nil
            archWV.onDidMoveToWindow = nil
        }
        webView.isHidden = true
        webView.removeFromSuperview()
    }

    public func load(url: URL) {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        runtime.blockedCount = 0
        runtime.loadError = nil
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.load(URLRequest(url: url))
        }
    }

    // 確定前に失敗したGETでは、WebViewのURLが前のページを指すことがある。
    internal var pendingMainRequest: URLRequest?
    internal var failedGET: URL?

    public func reload(ignoringCache: Bool = false) {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        let retryURL = runtime.loadError != nil ? failedGET : nil
        let initialURL = webView.url == nil && pendingMainRequest == nil
            ? (runtime.loadError?.url ?? runtime.url ?? initialRequestURL) : nil
        runtime.loadError = nil
        WebKitSPI.ensureResumed(webView) { [weak self] in
            guard let self else { return }
            if let retryURL = retryURL ?? initialURL {
                var request = URLRequest(url: retryURL)
                if ignoringCache {
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                }
                self.webView.load(request)
            } else if ignoringCache {
                self.webView.reloadFromOrigin()
            } else {
                self.webView.reload()
            }
        }
    }

    public func stopLoading() {
        retryController.cancelForUserNavigation()
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        WebKitSPI.performSafely("stopLoading") {
            webView.stopLoading()
        }
    }

    public func goBack() {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.goBack()
        }
    }

    public func goForward() {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.goForward()
        }
    }

    public func cachedSwipeSnapshot(for direction: SwipeNavigationDirection) -> CGImage? {
        let item: WKBackForwardListItem? = (direction == .back)
            ? webView.backForwardList.backItem
            : webView.backForwardList.forwardItem
        guard let item else { return nil }
        return snapshotCache.image(forItemID: ObjectIdentifier(item), urlString: item.url.absoluteString)
    }

    /// Captures a lightweight snapshot of the currently rendered page into `snapshotCache`
    /// so back/forward trackpad swipe animations always show the real page content (#16).
    /// When `requireVisibleInFront` is true (used for automatic post-load captures), hidden
    /// or background-prewarming WebViews behind another visible tab skip GPU readback.
    public func captureCurrentPageSnapshotIfReady(requireVisibleInFront: Bool = false) {
        guard !WebKitSPI.isSuspendedOrSuspending(webView),
              !webView.isHidden,
              webView.bounds.width >= 32,
              webView.bounds.height >= 32 else {
            return
        }
        if requireVisibleInFront {
            guard webView.window != nil,
                  webView.superview?.subviews.last === webView else {
                return
            }
        }
        let currentItem = webView.backForwardList.currentItem
        let itemID = currentItem.map { ObjectIdentifier($0) }
        let urlString = currentItem?.url.absoluteString ?? webView.url?.absoluteString ?? ""
        guard !urlString.isEmpty else { return }

        let now = ContinuousClock.now
        if let last = lastSnapshotCapture,
           last.itemID == itemID,
           last.urlString == urlString,
           now - last.at < Self.snapshotDedupeWindow {
            return
        }
        lastSnapshotCapture = (itemID: itemID, urlString: urlString, at: now)

        let config = WKSnapshotConfiguration()
        let cappedWidth = min(webView.bounds.width, 1200)
        config.snapshotWidth = NSNumber(value: Double(cappedWidth))
        config.afterScreenUpdates = false

        WebKitSPI.performSafely("captureSwipeSnapshot") {
            webView.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, let image else { return }
                var rect = CGRect(origin: .zero, size: image.size)
                guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                    return
                }
                self.snapshotCache.store(image: cgImage, forItemID: itemID, urlString: urlString)
            }
        }
    }

    internal func scheduleSettledSnapshotCapture() {
        // Under Low Power Mode skip speculative post-load GPU snapshots; navigation-time capture still runs.
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.captureCurrentPageSnapshotIfReady(requireVisibleInFront: true)
        }
    }

    internal static var nonControlledVideoOverlayFixCSS: String {
        PageSupportScripts.nonControlledVideoOverlayFixCSS
    }

    internal static var nonControlledVideoOverlayFixJS: String {
        PageSupportScripts.nonControlledVideoOverlayFixJS
    }

    internal static func nonControlledVideoOverlayFixJS(lowPowerMode: Bool) -> String {
        PageSupportScripts.nonControlledVideoOverlayFixJS(lowPowerMode: lowPowerMode)
    }

    /// Pushes a macOS Low Power Mode change into the main frame's video policy so the
    /// forced WebKit start-button suppression follows the live power state (#35).
    public func applyLowPowerVideoMode(_ enabled: Bool) {
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        let js = "window.__archVideoPolicy && window.__archVideoPolicy.setLowPower(\(enabled ? "true" : "false"));"
        WebKitSPI.performSafely("applyLowPowerVideoMode") {
            webView.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Resumes decorative muted autoplay/loop `<video>` elements (e.g. React avatar loops) that WebKit
    /// paused during off-window display hold or `setAllMediaPlaybackSuspended(true)`, and ensures the
    /// WebKit play-button overlay suppression stylesheet is mounted (#35).
    public func resumeMutedAutoplayVideosIfNeeded() {
        guard webView.window != nil, !webView.isHidden, !WebKitSPI.isSuspendedOrSuspending(webView) else {
            return
        }
        WebKitSPI.performSafely("resumeMutedAutoplayVideos") {
            webView.evaluateJavaScript(PageSupportScripts.resumeMutedAutoplayVideosJS, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Ensures WebKit's text caret blink animation and selection paint state recover cleanly
    /// whenever a tab returns to the foreground (fixes disappearing cursor in contenteditable
    /// inputs such as Muse without dispatching synthetic blur events, #91).
    public func restoreCaretAndInputReadinessIfNeeded(allowFirstResponderRestore: Bool = true) {
        guard webView.window != nil, !webView.isHidden else { return }
        WebKitSPI.ensureAnimationsPlaying(for: webView)
        if allowFirstResponderRestore {
            OpaqueWebHostNSView.restoreWebViewFirstResponderIfAppropriate(for: webView, in: webView.window)
        }
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        let nudgeJS = """
        (() => {
            const el = document.activeElement;
            if (!el) return;
            const editable = el.isContentEditable || el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && /^(text|search|url|email|password|tel|number)?$/i.test(el.type || 'text'));
            if (!editable) return;
            if (el.isContentEditable) {
                const sel = window.getSelection && window.getSelection();
                if (sel && sel.rangeCount > 0) {
                    const r = sel.getRangeAt(0).cloneRange();
                    sel.removeAllRanges();
                    sel.addRange(r);
                }
            }
        })();
        """
        WebKitSPI.performSafely("restoreCaretReadiness") {
            webView.evaluateJavaScript(nudgeJS, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    public func setPageZoom(_ zoom: Double) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "pageZoom") { [weak self] in
            guard let self else { return }
            if abs(self.webView.pageZoom - zoom) > 0.001 {
                self.webView.pageZoom = zoom
            }
        }
    }

    /// Builds a configured `NSPrintOperation` backed by `WKWebView.printOperation(with:)`
    /// for native macOS printing and Save-as-PDF (`⌘P`, #84).
    public func makePrintOperation(printInfo: NSPrintInfo = .shared) -> NSPrintOperation? {
        var operation: NSPrintOperation?
        WebKitSPI.performSafely("makePrintOperation") {
            let info = (printInfo.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            info.isVerticallyCentered = false
            info.isHorizontallyCentered = false
            let op = webView.printOperation(with: info)
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            let trimmedTitle = runtime.title.trimmingCharacters(in: .whitespacesAndNewlines)
            op.jobTitle = trimmedTitle.isEmpty ? (webView.title ?? "Arch") : trimmedTitle
            operation = op
        }
        return operation
    }

    /// Presents the native macOS print sheet (with PDF export support) for this tab (#84).
    public func printPage(printInfo: NSPrintInfo = .shared) {
        WebKitSPI.ensureResumed(webView) { [weak self] in
            guard let self, let op = self.makePrintOperation(printInfo: printInfo) else { return }
            if let window = self.webView.window {
                op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                op.run()
            }
        }
    }

    public func updateContentRules(
        configuration: TabEngineConfiguration,
        scriptTemplates: TabUserScriptTemplateCache? = nil
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        for contentRuleList in configuration.contentRuleLists {
            controller.add(contentRuleList)
        }
        updateUserScripts(configuration: configuration, scriptTemplates: scriptTemplates)
    }

    public func updateContentRules(
        contentRuleLists: [WKContentRuleList],
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        updateContentRules(
            configuration: TabEngineConfiguration(
                contentRuleLists: contentRuleLists,
                adBlockSettings: adBlockSettings,
                compiledAdBlock: compiledAdBlock,
                darkModeSettings: darkModeSettings,
                useOverlayScrollbars: useOverlayScrollbars,
                webFontConfig: webFontConfig,
                experimentalSettings: latestExperimentalSettings,
                bitwardenSettings: bitwardenSettings
            ),
            scriptTemplates: nil
        )
    }

    public func updateUserScripts(
        configuration: TabEngineConfiguration,
        scriptTemplates: TabUserScriptTemplateCache? = nil
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()

        // 1. Dark Mode (isolated .defaultClient world)
        let darkStartSource = scriptTemplates?.darkModeScript(settings: configuration.darkModeSettings)
            ?? DarkModeEngine.documentStartScript(settings: configuration.darkModeSettings)
        controller.addUserScript(WKUserScript(
            source: darkStartSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))

        // 2. Overlay Scrollbars (isolated .defaultClient world)
        if configuration.useOverlayScrollbars {
            let scrollbarSource = scriptTemplates?.overlayScrollbarEnabledScript()
                ?? OverlayScrollbarEngine.scriptSource(isEnabled: true)
            controller.addUserScript(WKUserScript(
                source: scrollbarSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }

        // 2b. Web Font Rendering & Family (isolated .defaultClient world)
        if configuration.webFontConfig.needsInjection {
            let fontSource = scriptTemplates?.webFontScript(config: configuration.webFontConfig)
                ?? WebFontEngine.scriptSource(config: configuration.webFontConfig)
            controller.addUserScript(WKUserScript(
                source: fontSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }

        // 2c. Non-controlled video overlay fix & muted autoplay recovery across all frames (#35)
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.nonControlledVideoOverlayFixJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))

        // 3. AdBlock: general cosmetic + telemetry relay in .defaultClient; YouTube JSON/player hooks in .page
        let ytEventChannel = "__yt_ab_\(bridgeChannelToken)"
        let generalCosmetic: String
        let youtubeHooks: String
        if let scriptTemplates {
            let pair = scriptTemplates.adBlockScripts(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
            generalCosmetic = pair.generalCosmetic
            youtubeHooks = pair.youtubeHooks
        } else {
            generalCosmetic = AdBlockEngine.generalCosmeticClientScriptSource(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
            youtubeHooks = AdBlockEngine.youtubePageUserScriptSource(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
        }
        if !generalCosmetic.isEmpty {
            controller.addUserScript(WKUserScript(
                source: generalCosmetic,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }
        if !youtubeHooks.isEmpty {
            controller.addUserScript(WKUserScript(
                source: youtubeHooks,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
        }

        // 4. Favicon observer & event-driven audio playback observer (isolated .defaultClient world)
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.faviconExtractorJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.mediaPlaybackObserverJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.clientErrorObserverJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        // 4b. Gemini WebChannel NWLoader bridge (#110): activates only on https://gemini.google.com
        controller.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.clientRelayScriptSource(channelToken: bridgeChannelToken),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.pageWorldXHRShimSource(channelToken: bridgeChannelToken),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        ))

        // 5. Bitwarden Autofill / Save (isolated .defaultClient) + stealth WebAuthn shim (.page when enabled)
        if configuration.bitwardenSettings.isEnabled {
            let clientVaultJS = WebAuthnBridge.clientWorldVaultScriptSource(
                passkeyEnabled: configuration.bitwardenSettings.enablePasskeyBridge,
                promptSavePasswords: configuration.bitwardenSettings.promptToSavePasswords,
                channelToken: bridgeChannelToken
            )
            controller.addUserScript(WKUserScript(
                source: clientVaultJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))

            if configuration.bitwardenSettings.enablePasskeyBridge {
                let pagePasskeyJS = WebAuthnBridge.pageWorldPasskeyShimSource(channelToken: bridgeChannelToken)
                controller.addUserScript(WKUserScript(
                    source: pagePasskeyJS,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                    in: .page
                ))
            }
        }
    }

    public func updateUserScripts(
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        updateUserScripts(
            configuration: TabEngineConfiguration(
                contentRuleLists: [],
                adBlockSettings: adBlockSettings,
                compiledAdBlock: compiledAdBlock,
                darkModeSettings: darkModeSettings,
                useOverlayScrollbars: useOverlayScrollbars,
                webFontConfig: webFontConfig,
                experimentalSettings: latestExperimentalSettings,
                bitwardenSettings: bitwardenSettings
            ),
            scriptTemplates: nil
        )
    }

    public func applyDarkModeLive(settings: DarkModeSettings) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "darkMode") { [weak self] in
            guard let self else { return }
            let host = URLResolver.host(for: self.webView.url ?? self.runtime.url)
            let config = settings.effectiveConfig(forHost: host)
            // 全体の設定を変えても、このタブの見え方が変わらないことがある。判定し直しを避ける。
            guard self.appliedColorConfig?.host != host || self.appliedColorConfig?.config != config else { return }
            self.appliedColorConfig = (host, config)
            let script = DarkModeEngine.liveUpdateScript(for: config)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
            PageColorFrames.shared.apply(config, in: self.webView)
        }
    }

    public func applyOverlayScrollbarLive(isEnabled: Bool) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "overlayScrollbar") { [weak self] in
            guard let self else { return }
            let script = OverlayScrollbarEngine.scriptSource(isEnabled: isEnabled)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    public func applyWebFontLive(config: WebFontConfig) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "webFont") { [weak self] in
            guard let self else { return }
            let script = WebFontEngine.scriptSource(config: config)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Evaluates fire-and-forget JavaScript in `.defaultClient` after ensuring the tab is resumed.
    public func evaluateClientScriptWhenResumed(_ script: String) {
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Evaluates JavaScript asynchronously in the isolated `.defaultClient` content world
    /// (invisible to page scripts, sharing the live DOM).
    /// When `wakeIfSuspended` is false and the tab is currently suspended, returns `nil` cleanly without waking it.
    public func evaluateJSInClientWorld(_ script: String, wakeIfSuspended: Bool = true) async throws -> String? {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            if !wakeIfSuspended {
                return nil
            }
            guard await WebKitSPI.resumePage(webView) else { return nil }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("evaluateJSInClientWorld") {
                webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value as? String)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: nil)
            }
        }
    }

    /// Evaluates JavaScript asynchronously in the `.page` content world (used for stealth diagnostics).
    public func evaluateJSInPageWorld(_ script: String) async throws -> String? {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            guard await WebKitSPI.resumePage(webView) else { return nil }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("evaluateJSInPageWorld") {
                webView.evaluateJavaScript(script, in: nil, in: .page) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value as? String)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: nil)
            }
        }
    }

    /// Public WebKit power-saving helper: suspends or resumes media playback when tab visibility changes.
    /// Defers safely if the page is currently suspended via `_suspendPage:` so WebKit never throws `NSInternalInconsistencyException`.
    public func setMediaPlaybackSuspended(_ suspended: Bool) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "mediaPlaybackSuspended") { [weak self] in
            guard let self else { return }
            self.webView.setAllMediaPlaybackSuspended(suspended) { [weak self] in
                guard !suspended else { return }
                Task { @MainActor [weak self] in
                    self?.resumeMutedAutoplayVideosIfNeeded()
                }
            }
        }
    }

    /// Synchronous audio check via WebKit's Private SPI (`_isPlayingAudio`).
    /// This is the single source of truth for "this tab is making sound right now" in synchronous
    /// call sites (tab switch, settings toggles, manual sleep); asynchronous call sites should
    /// prefer `isAudiblyPlaying()`, which also consults the public media playback state.
    public func isPlayingAudioNow() -> Bool {
        if runtime.isMuted {
            return false
        }
        let playing = WebKitSPI.isPlayingAudio(webView)
        if runtime.isPlayingAudio != playing {
            runtime.isPlayingAudio = playing
        }
        return playing
    }

    /// Refreshes `runtime.isPlayingAudio` from WebKit's `_isPlayingAudio` SPI (or DOM fallback)
    /// without introducing any polling timer (#82).
    public func refreshAudioPlaybackState(domHint: Bool? = nil) {
        let spiPlaying = WebKitSPI.isPlayingAudio(webView)
        let effective = spiPlaying || (domHint ?? false)
        if runtime.isPlayingAudio != effective {
            runtime.isPlayingAudio = effective
        }
        onAudioPlaybackStateChanged?(tabID, effective)
    }

    /// Mutes or unmutes this tab's audio output via `_setPageMuted:` (with JS fallback in Safe Mode, #82).
    public func setAudioMuted(_ muted: Bool) {
        runtime.isMuted = muted
        WebKitSPI.performOrDeferUntilResumed(webView, key: "audioMute") { [weak self] in
            guard let self else { return }
            let applied = WebKitSPI.setPageAudioMuted(muted, on: self.webView)
            if !applied {
                let js = """
                (() => {
                    for (const el of document.querySelectorAll('audio, video')) {
                        el.muted = \(muted ? "true" : "false");
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
            }
        }
    }

    /// Synchronous sleep-disabler check via WebKit's Private SPI (`_hasSleepDisabler`).
    public func hasSleepDisablerNow() -> Bool {
        WebKitSPI.hasSleepDisabler(webView)
    }

    /// Unified "do not stop this tab" check for every power path: a tab counts as playing when
    /// either the SPI audio flag or the public media playback state says so. Checking both keeps
    /// background YouTube/music alive even when one signal momentarily disagrees (e.g. buffering).
    public func isAudiblyPlaying() async -> Bool {
        if isPlayingAudioNow() {
            return true
        }
        return await isMediaPlaying()
    }

    /// Queries WebKit's public media playback state so auto-sleep avoids interrupting background audio/video.
    public func isMediaPlaying() async -> Bool {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            return false
        }
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("requestMediaPlaybackState") {
                webView.requestMediaPlaybackState { state in
                    continuation.resume(returning: state == .playing)
                }
            }
            if !dispatched {
                continuation.resume(returning: false)
            }
        }
    }

    /// Marks the tab's first navigation as settled and schedules promotion of deferred
    /// throttling/suspension policies (`inactiveSchedulingPolicy`, `ShouldTakeNearSuspendedAssertions`,
    /// escalating timer throttling, Deep Page Suspend) after `hydrationGraceDelay` so SPAs
    /// (e.g. Muse, #64, #70, #90, #99) can finish post-shell fetch/IndexedDB/WebSocket hydration cleanly.
    internal func markInitialLoadSettled() {
        retryController.cancelCancelledLoadRecovery()
        (webView as? ArchWebView)?.loadingBackdrop = nil
        guard !hasSettledInitialLoad else { return }
        hasSettledInitialLoad = true

        guard Self.requiresHydrationGrace(for: latestExperimentalSettings) else {
            hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: webView,
                settings: latestExperimentalSettings,
                isInitialLoadSettled: true
            )
            return
        }

        if hydrationGraceDelay <= .zero {
            hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: webView,
                settings: latestExperimentalSettings,
                isInitialLoadSettled: true
            )
            return
        }

        hasCompletedHydrationGrace = false
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: false
        )
        suspendPolicyPromotionTask?.cancel()
        let delay = hydrationGraceDelay
        suspendPolicyPromotionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.suspendPolicyPromotionTask = nil
            self.hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: self.webView,
                settings: self.latestExperimentalSettings,
                isInitialLoadSettled: self.isReadyForBackgroundThrottling
            )
        }
    }

    /// 認証リダイレクト（例: facebook.com/aymh/redirect-cycle → muse.ai）のように
    /// 中間ページの didFinish 直後に別ホストの本ページへ遷移した際、本体ロードとハイドレーションの
    /// 完了までタイマースロットリングや休眠を抑止し直す (#130)。
    internal func resetInitialLoadProtectionForCrossHostTransition() {
        suspendPolicyPromotionTask?.cancel()
        suspendPolicyPromotionTask = nil
        hasSettledInitialLoad = false
        hasCompletedHydrationGrace = !Self.requiresHydrationGrace(for: latestExperimentalSettings)
        crossHostProtectionResetCount += 1
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: false
        )
    }

    /// Delegates experimental WebKit SPI preference updates to the isolated `WebKitSPI` module.
    public func applyExperimentalSettings(_ settings: ExperimentalEngineSettings) {
        if !settings.masterSPIEnabled { removeResourceObserver() }
        latestExperimentalSettings = settings
        webView.isInspectable = settings.enableWebInspector
        if !Self.requiresHydrationGrace(for: settings) {
            suspendPolicyPromotionTask?.cancel()
            suspendPolicyPromotionTask = nil
            hasCompletedHydrationGrace = true
        }
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: settings,
            isInitialLoadSettled: isReadyForBackgroundThrottling
        )
    }

    /// ユーザーがタブを前面で選択・操作したことを記録する (#162)。
    public func markActivatedByUser() {
        hasBeenActivatedByUser = true
    }

    /// 暖気・ハイドレーション待機が完了した際に、残りの猶予タイマーを前倒し完了する (#162)。
    public func finishHydrationGraceEarlyForWarmFreeze() {
        suspendPolicyPromotionTask?.cancel()
        suspendPolicyPromotionTask = nil
        hasCompletedHydrationGrace = true
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: isReadyForBackgroundThrottling
        )
    }

    private var isActivatedInteractiveSite: Bool {
        guard hasBeenActivatedByUser else { return false }
        let host = (webView.url ?? runtime.url)?.host?.lowercased() ?? ""
        let interactiveHosts = ["chatgpt.com", "gemini.google.com", "claude.ai", "muse.ai"]
        return interactiveHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// AI チャット等の対話型 SPA が現在ストリーミング応答を生成中かを軽量 DOM 検査で判定する (#162)。
    /// 未操作の暖気タブでは生成中になり得ないため即座に `false` を返し、
    /// 判定不能（JS 評価失敗等）な場合は応答中断を防ぐため安全側（`true`）へ倒す。
    public func isLikelyGeneratingInteractiveResponse() async -> Bool {
        guard isActivatedInteractiveSite else { return false }
        if webView.isLoading { return true }
        if WebKitSPI.isSuspendedOrSuspending(webView) { return false }

        let probeJS = """
        (() => {
            const selectors = [
                'button[data-testid="stop-button"]',
                'button[aria-label*="Stop" i]',
                'button[aria-label*="停止"]',
                '.result-streaming',
                '[data-is-streaming="true"]',
                '[aria-busy="true"]'
            ];
            for (const sel of selectors) {
                for (const el of document.querySelectorAll(sel)) {
                    if (el.getClientRects().length && getComputedStyle(el).visibility !== "hidden") return true;
                }
            }
            return false;
        })();
        """
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("isLikelyGeneratingInteractiveResponse") {
                webView.evaluateJavaScript(probeJS, in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: (value as? Bool) ?? false)
                    case .failure:
                        // 判定に失敗した場合は安全側（生成中扱い）にして応答中断を防ぐ
                        continuation.resume(returning: true)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: true)
            }
        }
    }

    /// スクリプトの読み込みや再試行が続いているか (#184)。判定できない場合は凍結を見送る側に倒す。
    public func hasPendingScriptWork() async -> Bool {
        if WebKitSPI.isSuspendedOrSuspending(webView) { return false }
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("hasPendingScriptWork") {
                webView.evaluateJavaScript("window.__archScriptsBusy?.() === true", in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: (value as? Bool) ?? false)
                    case .failure:
                        continuation.resume(returning: true)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: true)
            }
        }
    }

    /// Warm-and-Freeze (#162): 暖気・ハイドレーション完了済みの非表示タブを
    /// WebKit `_suspendPage:` で完全凍結し、CPU 起床ゼロ・タイル VRAM 解放のまま即復帰可能にする。
    @discardableResult
    public func freezeForWarmStandby(settings: ExperimentalEngineSettings) async -> Bool {
        guard settings.masterSPIEnabled,
              !WebKitSPI.isSafeModeActive,
              hasSettledInitialLoad,
              !webView.isLoading,
              !isPlayingAudioNow() else {
            return false
        }

        finishHydrationGraceEarlyForWarmFreeze()

        var standbySettings = settings
        standbySettings.disableAggressiveTileRetention = true
        standbySettings.enableBackgroundAnimationFreeze = true
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: standbySettings,
            isInitialLoadSettled: true
        )
        // アニメーションを止めてから `_suspendPage:` を実行（ホスト退避は WebKitSPI 側で自動実施）
        WebKitSPI.setBackgroundState(
            isBackground: true,
            for: webView,
            settings: {
                var animOnly = standbySettings
                animOnly.enableDeepPageSuspend = false
                return animOnly
            }(),
            isAudible: false,
            isInitialLoadSettled: true,
            deepSuspendGrace: .zero
        )
        return await WebKitSPI.suspendPage(webView)
    }

    /// Delegates background animation freeze & optional deep page suspend to `WebKitSPI`.
    /// `isAudible` carries BrowserStore's grace-aware audible judgment so Deep Page Suspend
    /// honors the same exemption as every other power-saving path.
    /// Holds off background throttling/freezing until BOTH initial navigation AND SPA hydration
    /// grace complete (`isReadyForBackgroundThrottling`), preventing brief app focus loss during
    /// cold SPA boot from freezing hydration (#99).
    public func setBackgroundPowerState(
        _ isBackground: Bool,
        settings: ExperimentalEngineSettings,
        isAudible: Bool = false,
        allowDeepPageSuspend: Bool = true,
        deepSuspendGrace: Duration = WebKitSPI.defaultDeepSuspendGraceDelay
    ) {
        latestExperimentalSettings = settings
        var effective = settings
        // 生成中の応答やWebSocketをタブ切替で中断しない（未操作の暖気専用タブは対象外）。
        let interactive = isActivatedInteractiveSite
        if interactive { effective.enableBackgroundAnimationFreeze = false }
        if interactive || !allowDeepPageSuspend || (isBackground && webView.isLoading) {
            effective.enableDeepPageSuspend = false
            if isBackground && webView.isLoading {
                effective.enableBackgroundAnimationFreeze = false
            }
        }
        WebKitSPI.setBackgroundState(
            isBackground: isBackground,
            for: webView,
            settings: effective,
            isAudible: isAudible,
            isInitialLoadSettled: isReadyForBackgroundThrottling,
            deepSuspendGrace: deepSuspendGrace
        )
    }

    public func spiDiagnostics() -> WebKitTabDiagnostics {
        WebKitSPI.inspectTab(webView)
    }

}
