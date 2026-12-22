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

    public var onMetadataChanged: ((UUID, String?, String?) -> Void)?
    public var onOpenNewTab: ((URL, UUID) -> Void)?
    public var onDidCommitNavigation: ((UUID, URL?) -> Void)?
    public var onDidFinishLoad: ((UUID, URL?) -> Void)?
    public var onDidFailLoad: ((UUID) -> Void)?
    /// True once the tab's first navigation has settled (finished or failed) or if the tab had
    /// no initial URL. While false, `.suspend` scheduling and `_suspendPage:` are held back so
    /// initial loads cannot stall in a suspended background process.
    public private(set) var hasSettledInitialLoad: Bool
    private var latestExperimentalSettings: ExperimentalEngineSettings
    internal var cancelledLoadRecoveryTask: Task<Void, Never>?
    /// Answers open-panel (file chooser) requests in place of an NSOpenPanel.
    /// Production leaves this nil so a real panel is presented; tests set it to
    /// observe and answer requests without UI. The handler must eventually call
    /// the completion with the chosen URLs, or nil to cancel.
    public var openPanelPresenter: (@MainActor (WKOpenPanelParameters, @escaping @MainActor @Sendable ([URL]?) -> Void) -> Void)?
    public var onFaviconChanged: ((UUID, String) -> Void)?
    public var onWebAuthnCreate: ((WebAuthnCreateRequest) -> Void)?
    public var onWebAuthnGet: ((WebAuthnGetRequest) -> Void)?
    public var onCredentialsSubmitted: ((String, String, String, String, String) -> Void)?

    private var observations: [NSKeyValueObservation] = []
    private var powerStateObserver: NSObjectProtocol?
    /// Per-tab random token for `.page` <-> `.defaultClient` CustomEvent channels
    /// so zero `window.webkit.messageHandlers` or `window.__arch*` globals are ever exposed to websites.
    private let bridgeChannelToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    public init(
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
        self.tabID = tab.id
        self.spaceID = space.id
        self.runtime = TabRuntimeState(title: tab.title, url: tab.url)
        let initialSettled = (tab.url == nil)
        self.hasSettledInitialLoad = initialSettled
        self.latestExperimentalSettings = experimentalSettings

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
            settings: experimentalSettings,
            isInitialLoadSettled: initialSettled
        )

        let controller = WKUserContentController()
        for contentRuleList in contentRuleLists {
            controller.add(contentRuleList)
        }
        config.userContentController = controller

        let archWebView = ArchWebView(frame: .zero, configuration: config)
        self.webView = archWebView
        // Rely on `config.applicationNameForUserAgent` (native WebKit Safari UA) instead of overriding
        // `customUserAgent` so HTTP headers, navigator.userAgent, and workers match real macOS Safari 100%.
        self.webView.allowsBackForwardNavigationGestures = true
        self.webView.allowsMagnification = true
        self.webView.isInspectable = experimentalSettings.enableWebInspector
        // Keep WKWebView opaque (drawsBackground = true) so WindowServer can occlusion-cull
        // behind the web viewport instead of alpha-blending the entire screen every frame.
        self.webView.underPageBackgroundColor = .windowBackgroundColor

        super.init()

        archWebView.swipeSnapshotProvider = { [weak self] direction in
            self?.cachedSwipeSnapshot(for: direction)
        }
        archWebView.onBecameVisibleInWindow = { [weak self] in
            self?.resumeMutedAutoplayVideosIfNeeded()
        }

        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self

        // Register ALL script message handlers exclusively in `WKContentWorld.defaultClient`
        // so `window.webkit` stays strictly `undefined` in `.page` (matching real Safari and
        // preventing Google Sign-In / OAuth "This browser or app may not be secure" errors).
        let weakHandler = WeakScriptMessageHandler(self)
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archAdBlock")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archFavicon")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archWebAuthn")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "archAutofill")

        updateUserScripts(
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlock,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: useOverlayScrollbars,
            webFontConfig: webFontConfig,
            bitwardenSettings: bitwardenSettings
        )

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

        if let initialURL = tab.url {
            self.webView.load(URLRequest(url: initialURL))
        }
    }

    deinit {
        observations.forEach { $0.invalidate() }
    }

    public func teardown() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
            self.powerStateObserver = nil
        }
        WebKitSPI.unregister(webView)
        WebKitSPI.performSafely("teardown.stopLoading") {
            webView.stopLoading()
        }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archAdBlock", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archFavicon", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archWebAuthn", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "archAutofill", contentWorld: .defaultClient)
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = nil
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
        snapshotCache.clear()
        if let archWV = webView as? ArchWebView {
            archWV.swipeSnapshotProvider = nil
            archWV.onBecameVisibleInWindow = nil
        }
        webView.removeFromSuperview()
    }

    public func load(url: URL) {
        captureCurrentPageSnapshotIfReady()
        runtime.blockedCount = 0
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.load(URLRequest(url: url))
        }
    }

    public func reload() {
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.reload()
        }
    }

    public func stopLoading() {
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        WebKitSPI.performSafely("stopLoading") {
            webView.stopLoading()
        }
    }

    public func goBack() {
        captureCurrentPageSnapshotIfReady()
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.goBack()
        }
    }

    public func goForward() {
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
    public func captureCurrentPageSnapshotIfReady() {
        guard !WebKitSPI.isSuspendedOrSuspending(webView),
              webView.bounds.width >= 32,
              webView.bounds.height >= 32 else {
            return
        }
        let currentItem = webView.backForwardList.currentItem
        let itemID = currentItem.map { ObjectIdentifier($0) }
        let urlString = currentItem?.url.absoluteString ?? webView.url?.absoluteString ?? ""
        guard !urlString.isEmpty else { return }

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
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.captureCurrentPageSnapshotIfReady()
        }
    }

    /// Document-start user script (injected in `.defaultClient` across all frames) that matches
    /// Chromium/Arc behavior for non-controlled `<video>` elements (#35):
    /// 1. Suppresses WebKit's native Shadow DOM play-button / media-control overlay on `video:not([controls])`
    ///    (React sets `.muted = true` as a JS property without the `[muted]` HTML attribute, so matching
    ///    `video:not([controls])` is required and never affects custom HTML players or `<video controls>`).
    /// 2. Automatically resumes decorative muted `autoplay` / `loop` videos via lightweight capture-phase
    ///    media events and `visibilitychange` (zero polling, zero MutationObserver).
    internal static let nonControlledVideoOverlayFixCSS: String = """
    video:not([controls])::-webkit-media-controls,
    video:not([controls])::-webkit-media-controls-panel,
    video:not([controls])::-webkit-media-controls-start-playback-button,
    video:not([controls])::-webkit-media-controls-overlay-play-button,
    video:not([controls])::-webkit-media-controls-play-button {
        display: none !important;
        opacity: 0 !important;
        pointer-events: none !important;
        -webkit-appearance: none !important;
        width: 0 !important;
        height: 0 !important;
    }
    """

    internal static var nonControlledVideoOverlayFixJS: String {
        nonControlledVideoOverlayFixJS(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// macOS の低電力モード（または強い熱制御）中、WebKit は `autoplay` 属性付き動画の再生を
    /// ユーザー操作まで拒否し、`HTMLMediaElement::shouldForceControlsDisplay()` によって
    /// `controls` 属性が無くてもモダンメディアコントロール（中央の再生ボタン）を強制表示する。
    /// Chromium（Arc）はこの制限を持たないため Arc では出ない。低電力モードの切替で出たり
    /// 出なかったりするのはこのため（#35）。
    ///
    /// 対策: `controls` 無しの `autoplay` 動画の再生が `NotAllowedError` で拒否されたら、
    /// `autoplay` 属性を外して強制表示条件を偽にし、`controls` 属性を一度付け外しして
    /// コントロール側 MutationObserver に可視性を再評価させてボタンを消す。元の自動再生意図は
    /// 保持し、最初の信頼済みユーザー操作（クリック・キー入力）で `play()` し直す。
    /// 低電力モード中だけ挿入時点で検知する MutationObserver を動かし、表示前に消す。
    internal static func nonControlledVideoOverlayFixJS(lowPowerMode: Bool) -> String {
        """
    (() => {
        if (window.__archVideoPolicy) return;
        const STYLE_ID = 'arch-non-controlled-video-overlay-fix';
        const CSS_TEXT = \(String(reflecting: ManagedWebTab.nonControlledVideoOverlayFixCSS));
        let lowPower = \(lowPowerMode ? "true" : "false");
        const pending = new Set();
        let gestureArmed = false;
        let observer = null;
        function isNonControlled(v) {
            return Boolean(v) && v.tagName === 'VIDEO' && !v.controls && !v.hasAttribute('controls');
        }
        function playPending() {
            for (const v of Array.from(pending)) {
                if (!v.isConnected || !v.paused || v.ended) {
                    pending.delete(v);
                    continue;
                }
                try {
                    const p = v.play();
                    if (p && typeof p.then === 'function') {
                        p.then(() => { pending.delete(v); if (!pending.size) disarmGesture(); }, () => {});
                    }
                } catch (_) {}
            }
            if (!pending.size) disarmGesture();
        }
        function onGesture(e) {
            if (e && e.isTrusted === false) return;
            playPending();
        }
        const GESTURES = ['pointerdown', 'mousedown', 'keydown', 'touchend'];
        function armGesture() {
            if (gestureArmed) return;
            gestureArmed = true;
            for (const t of GESTURES) window.addEventListener(t, onGesture, true);
        }
        function disarmGesture() {
            if (!gestureArmed) return;
            gestureArmed = false;
            for (const t of GESTURES) window.removeEventListener(t, onGesture, true);
        }
        function suppressForcedStartButton(v) {
            if (!isNonControlled(v)) return;
            if (v.hasAttribute('autoplay')) v.removeAttribute('autoplay');
            // Re-run modern media controls' availability check (it observes only `controls`).
            v.setAttribute('controls', '');
            v.removeAttribute('controls');
            pending.add(v);
            armGesture();
        }
        function probeAutoplay(v) {
            if (!isNonControlled(v) || !v.hasAttribute('autoplay') || !v.paused || pending.has(v)) return;
            let p;
            try { p = v.play(); } catch (_) { return; }
            if (p && typeof p.catch === 'function') {
                p.catch((err) => {
                    if (err && err.name === 'NotAllowedError') suppressForcedStartButton(v);
                });
            }
        }
        function scan(node) {
            if (!node || node.nodeType !== 1) return;
            if (node.tagName === 'VIDEO') { probeAutoplay(node); return; }
            if (!node.firstElementChild) return;
            const videos = node.getElementsByTagName('video');
            for (let i = 0; i < videos.length; i++) probeAutoplay(videos[i]);
        }
        function startObserver() {
            if (observer) return;
            observer = new MutationObserver((records) => {
                for (const r of records) {
                    if (r.type === 'attributes') { probeAutoplay(r.target); continue; }
                    for (const n of r.addedNodes) scan(n);
                }
            });
            observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['autoplay'] });
            scan(document.documentElement);
        }
        function stopObserver() {
            if (!observer) return;
            observer.disconnect();
            observer = null;
        }
        Object.defineProperty(window, '__archVideoPolicy', {
            value: Object.freeze({
                setLowPower(enabled) {
                    lowPower = Boolean(enabled);
                    if (lowPower) { startObserver(); } else { stopObserver(); playPending(); }
                },
                pendingCount() { return pending.size; }
            }),
            configurable: false, enumerable: false, writable: false
        });
        if (lowPower) startObserver();
        function ensureStyle() {
            if (document.getElementById(STYLE_ID)) return;
            const mount = document.head || document.documentElement;
            if (!mount) return;
            const style = document.createElement('style');
            style.id = STYLE_ID;
            style.textContent = CSS_TEXT;
            mount.appendChild(style);
        }
        function tryResumeVideo(v) {
            if (!v || v.tagName !== 'VIDEO') return;
            if (v.controls || v.hasAttribute('controls')) return;
            if (pending.has(v)) return;
            if (v.hasAttribute('autoplay') && v.paused && !v.ended) { probeAutoplay(v); return; }
            const isMuted = Boolean(v.muted || v.defaultMuted || v.hasAttribute('muted'));
            const isDecorativeAutoplay = Boolean(v.autoplay || v.loop || v.hasAttribute('autoplay') || v.hasAttribute('loop'));
            if (isMuted && isDecorativeAutoplay && v.paused && !v.ended) {
                try {
                    const p = v.play();
                    if (p && typeof p.catch === 'function') p.catch(() => {});
                } catch (_) {}
            }
        }
        function resumeAll() {
            ensureStyle();
            if (document.hidden) return;
            const videos = document.querySelectorAll('video');
            for (const v of videos) {
                tryResumeVideo(v);
            }
        }
        ensureStyle();
        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', resumeAll, { once: true });
        } else {
            resumeAll();
        }
        document.addEventListener('loadeddata', (e) => {
            if (!document.hidden) tryResumeVideo(e.target);
        }, true);
        document.addEventListener('canplay', (e) => {
            if (!document.hidden) tryResumeVideo(e.target);
        }, true);
        document.addEventListener('visibilitychange', () => {
            if (!document.hidden) resumeAll();
        });
    })();
    """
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
        let js = """
        (() => {
            const STYLE_ID = 'arch-non-controlled-video-overlay-fix';
            if (!document.getElementById(STYLE_ID)) {
                const mount = document.head || document.documentElement;
                if (mount) {
                    const style = document.createElement('style');
                    style.id = STYLE_ID;
                    style.textContent = \(String(reflecting: ManagedWebTab.nonControlledVideoOverlayFixCSS));
                    mount.appendChild(style);
                }
            }
            const videos = document.querySelectorAll('video');
            for (const v of videos) {
                if (v.controls || v.hasAttribute('controls')) continue;
                const isMuted = Boolean(v.muted || v.defaultMuted || v.hasAttribute('muted'));
                const isDecorativeAutoplay = Boolean(v.autoplay || v.loop || v.hasAttribute('autoplay') || v.hasAttribute('loop'));
                if (isMuted && isDecorativeAutoplay && v.paused && !v.ended) {
                    try {
                        const p = v.play();
                        if (p && typeof p.catch === 'function') p.catch(() => {});
                    } catch (_) {}
                }
            }
        })();
        """
        WebKitSPI.performSafely("resumeMutedAutoplayVideos") {
            webView.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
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

    public func updateContentRules(
        contentRuleLists: [WKContentRuleList],
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        for contentRuleList in contentRuleLists {
            controller.add(contentRuleList)
        }
        updateUserScripts(
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlock,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: useOverlayScrollbars,
            webFontConfig: webFontConfig,
            bitwardenSettings: bitwardenSettings
        )
    }

    public func updateUserScripts(
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()

        // 1. Dark Mode (isolated .defaultClient world)
        let darkStartSource = DarkModeEngine.documentStartScript(settings: darkModeSettings)
        let darkScript = WKUserScript(
            source: darkStartSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        controller.addUserScript(darkScript)

        // 2. Overlay Scrollbars (isolated .defaultClient world)
        if useOverlayScrollbars {
            let scrollbarScript = WKUserScript(
                source: OverlayScrollbarEngine.scriptSource(isEnabled: true),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            )
            controller.addUserScript(scrollbarScript)
        }

        // 2b. Web Font Rendering & Family (isolated .defaultClient world)
        if webFontConfig.needsInjection {
            let fontScript = WKUserScript(
                source: WebFontEngine.scriptSource(config: webFontConfig),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            )
            controller.addUserScript(fontScript)
        }

        // 2c. Non-controlled video overlay fix & muted autoplay recovery across all frames (#35)
        controller.addUserScript(WKUserScript(
            source: Self.nonControlledVideoOverlayFixJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))

        // 3. AdBlock: general cosmetic + telemetry relay in .defaultClient; YouTube JSON/player hooks in .page
        let ytEventChannel = "__yt_ab_\(bridgeChannelToken)"
        let generalCosmetic = AdBlockEngine.generalCosmeticClientScriptSource(
            settings: adBlockSettings,
            compiled: compiledAdBlock,
            eventChannel: ytEventChannel
        )
        if !generalCosmetic.isEmpty {
            controller.addUserScript(WKUserScript(
                source: generalCosmetic,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }
        let youtubeHooks = AdBlockEngine.youtubePageUserScriptSource(
            settings: adBlockSettings,
            compiled: compiledAdBlock,
            eventChannel: ytEventChannel
        )
        if !youtubeHooks.isEmpty {
            controller.addUserScript(WKUserScript(
                source: youtubeHooks,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
        }

        // 4. Favicon observer (isolated .defaultClient world)
        let faviconObserverScript = WKUserScript(
            source: Self.faviconExtractorJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        controller.addUserScript(faviconObserverScript)

        // 5. Bitwarden Autofill / Save (isolated .defaultClient) + stealth WebAuthn shim (.page when enabled)
        if bitwardenSettings.isEnabled {
            let clientVaultJS = WebAuthnBridge.clientWorldVaultScriptSource(
                passkeyEnabled: bitwardenSettings.enablePasskeyBridge,
                promptSavePasswords: bitwardenSettings.promptToSavePasswords,
                channelToken: bridgeChannelToken
            )
            controller.addUserScript(WKUserScript(
                source: clientVaultJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))

            if bitwardenSettings.enablePasskeyBridge {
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

    private static let faviconExtractorJS: String = """
    (function() {
        let lastSent = '';
        function pickBestIcon() {
            const links = Array.from(document.querySelectorAll('link[rel~="icon"]'));
            if (!links.length) return;
            const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
            let bestHref = '';
            let bestScore = -999;

            for (const link of links) {
                const href = link.href;
                if (!href || !href.startsWith('http')) continue;
                const rel = (link.getAttribute('rel') || '').toLowerCase();
                if (rel.includes('mask-icon') || rel.includes('apple-touch-icon')) continue;
                const type = (link.getAttribute('type') || '').toLowerCase();
                const media = (link.getAttribute('media') || '').toLowerCase();
                const lower = href.toLowerCase();

                let score = 10;
                if (type.includes('svg') || lower.endsWith('.svg')) score += 40;
                else if (type.includes('png') || lower.endsWith('.png')) score += 25;
                if (media.includes('dark')) score += prefersDark ? 60 : -50;
                if (media.includes('light')) score += prefersDark ? -30 : 60;
                if (lower.includes('dark')) score += prefersDark ? 20 : -20;

                if (score > bestScore) {
                    bestScore = score;
                    bestHref = href;
                }
            }

            if (bestHref && bestHref !== lastSent) {
                lastSent = bestHref;
                try {
                    window.webkit?.messageHandlers?.archFavicon?.postMessage({
                        host: window.location.hostname || '',
                        href: bestHref
                    });
                } catch (_) {}
            }
        }

        pickBestIcon();
        setTimeout(pickBestIcon, 600);
        if (document.head) {
            const obs = new MutationObserver(() => pickBestIcon());
            obs.observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ['href'] });
        }
    })();
    """

    public func applyDarkModeLive(settings: DarkModeSettings) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "darkMode") { [weak self] in
            guard let self else { return }
            let host = URLResolver.host(for: self.webView.url ?? self.runtime.url)
            let config = settings.effectiveConfig(forHost: host)
            let script = DarkModeEngine.liveUpdateScript(for: config)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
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
            await WebKitSPI.ensureResumedAsync(webView)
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
            await WebKitSPI.ensureResumedAsync(webView)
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
        spiDiagnostics().isPlayingAudio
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

    /// Marks the tab's first navigation as settled and restores the user's configured
    /// `inactiveSchedulingPolicy` (e.g. `.suspend`) if it was relaxed during initial boot.
    internal func markInitialLoadSettled() {
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
        guard !hasSettledInitialLoad else { return }
        hasSettledInitialLoad = true
        WebKitSPI.applyEffectiveInactiveSchedulingPolicy(
            latestExperimentalSettings.inactiveSchedulingPolicy,
            isInitialLoadSettled: true,
            to: webView.configuration.preferences
        )
    }

    /// Delegates experimental WebKit SPI preference updates to the isolated `WebKitSPI` module.
    public func applyExperimentalSettings(_ settings: ExperimentalEngineSettings) {
        latestExperimentalSettings = settings
        webView.isInspectable = settings.enableWebInspector
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: settings,
            isInitialLoadSettled: hasSettledInitialLoad
        )
    }

    /// Delegates background animation freeze & optional deep page suspend to `WebKitSPI`.
    /// `isAudible` carries BrowserStore's grace-aware audible judgment so Deep Page Suspend
    /// honors the same exemption as every other power-saving path.
    public func setBackgroundPowerState(_ isBackground: Bool, settings: ExperimentalEngineSettings, isAudible: Bool = false) {
        latestExperimentalSettings = settings
        WebKitSPI.setBackgroundState(
            isBackground: isBackground,
            for: webView,
            settings: settings,
            isAudible: isAudible,
            isInitialLoadSettled: hasSettledInitialLoad
        )
    }

    public func spiDiagnostics() -> WebKitTabDiagnostics {
        WebKitSPI.inspectTab(webView)
    }

    public func clearFindInPage() {
        WebKitSPI.performSafely("clearFindInPage") {
            let config = WKFindConfiguration()
            webView.find("", configuration: config) { _ in }
            webView.evaluateJavaScript(
                "try { window.getSelection()?.removeAllRanges(); } catch (_) {}",
                in: nil,
                in: .defaultClient,
                completionHandler: nil
            )
        }
    }

    public func focusWebView() {
        webView.window?.makeFirstResponder(webView)
    }

    public func findInPage(query: String, backwards: Bool = false) async -> PageFindResult {
        let trimmed = query
        guard !trimmed.isEmpty else {
            clearFindInPage()
            return PageFindResult(matchFound: false, currentIndex: 0, totalMatches: 0)
        }
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            await WebKitSPI.ensureResumedAsync(webView)
        }

        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true

        let matchFound: Bool = await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("findInPage") {
                webView.find(trimmed, configuration: config) { result in
                    continuation.resume(returning: result.matchFound)
                }
            }
            if !dispatched {
                continuation.resume(returning: false)
            }
        }

        let counts = await countPageFindMatches(query: trimmed)
        let total = matchFound ? max(counts.total, 1) : counts.total
        let current: Int
        if !matchFound || total == 0 {
            current = 0
        } else if counts.current > 0 {
            current = min(counts.current, total)
        } else {
            current = 1
        }
        return PageFindResult(matchFound: matchFound, currentIndex: current, totalMatches: total)
    }

    private func countPageFindMatches(query: String) async -> (current: Int, total: Int) {
        guard let encoded = try? JSONEncoder().encode(query),
              let literal = String(data: encoded, encoding: .utf8) else {
            return (0, 0)
        }
        let js = """
        (() => {
            const needle = (\(literal)).toLowerCase();
            if (!needle || !document.body) return JSON.stringify({ current: 0, total: 0 });
            const sel = window.getSelection();
            const selRange = (sel && sel.rangeCount > 0) ? sel.getRangeAt(0) : null;
            const skipTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA']);
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            let total = 0;
            let current = 0;
            let node;
            while ((node = walker.nextNode())) {
                const parent = node.parentElement;
                if (!parent || skipTags.has(parent.tagName)) continue;
                if (parent.offsetParent === null && parent !== document.body && getComputedStyle(parent).display === 'none') continue;
                const text = (node.nodeValue || '').toLowerCase();
                if (!text) continue;
                let pos = 0;
                while ((pos = text.indexOf(needle, pos)) !== -1) {
                    total++;
                    if (current === 0 && selRange && selRange.startContainer === node && pos === selRange.startOffset) {
                        current = total;
                    }
                    pos += needle.length;
                }
            }
            return JSON.stringify({ current, total });
        })();
        """
        guard let raw = try? await evaluateJSInClientWorld(js, wakeIfSuspended: false),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Int] else {
            return (0, 0)
        }
        return (obj["current"] ?? 0, obj["total"] ?? 0)
    }

    public func resolveWebAuthnRequest(requestId: String, resultJSON: String) {
        guard let idData = try? JSONEncoder().encode(requestId),
              let idLiteral = String(data: idData, encoding: .utf8) else { return }
        let js = "window.__archWebAuthnResolve && window.__archWebAuthnResolve(\(idLiteral), \(resultJSON));"
        evaluateClientScriptWhenResumed(js)
    }

    public func fillCredentials(username: String, password: String) {
        guard let uData = try? JSONEncoder().encode(username),
              let pData = try? JSONEncoder().encode(password),
              let uLit = String(data: uData, encoding: .utf8),
              let pLit = String(data: pData, encoding: .utf8) else { return }
        let js = "window.__archFillCredentials && window.__archFillCredentials(\(uLit), \(pLit));"
        evaluateClientScriptWhenResumed(js)
    }

    private func setupObservations() {
        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let newTitle = self.webView.title, !newTitle.isEmpty {
                        self.runtime.title = newTitle
                        self.onMetadataChanged?(self.tabID, newTitle, nil)
                    }
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let newURL = self.webView.url
                    self.runtime.url = newURL
                    if let urlString = newURL?.absoluteString {
                        self.onMetadataChanged?(self.tabID, nil, urlString)
                        self.scheduleSettledSnapshotCapture()
                    }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.isLoading = self.webView.isLoading
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.estimatedProgress = self.webView.estimatedProgress
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.canGoBack = self.webView.canGoBack
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.canGoForward = self.webView.canGoForward
                }
            }
        ]
    }

}
