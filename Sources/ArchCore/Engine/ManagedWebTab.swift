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
    public var onDidFinishLoad: ((UUID, URL?) -> Void)?
    public var onDidFailLoad: ((UUID) -> Void)?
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
    /// Per-tab random token for `.page` <-> `.defaultClient` CustomEvent channels
    /// so zero `window.webkit.messageHandlers` or `window.__arch*` globals are ever exposed to websites.
    private let bridgeChannelToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    public init(
        tab: BrowserTab,
        space: Space,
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

        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: space.profileID)
        config.applicationNameForUserAgent = "Version/\(MediaCompatibility.safariVersionString) Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        WebKitSPI.applyConfiguration(config, settings: experimentalSettings)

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

    private func scheduleSettledSnapshotCapture() {
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.captureCurrentPageSnapshotIfReady()
        }
    }

    /// Resumes decorative muted autoplay `<video>` elements (e.g. avatar loops) that WebKit
    /// paused with `NotAllowedError` while this WebView loaded off-window during display hold,
    /// and hides the stray center play-button overlay on non-controlled muted autoplay videos (#35).
    public func resumeMutedAutoplayVideosIfNeeded() {
        guard webView.window != nil, !webView.isHidden, !WebKitSPI.isSuspendedOrSuspending(webView) else {
            return
        }
        let js = """
        (() => {
            const STYLE_ID = 'arch-muted-autoplay-overlay-fix';
            if (!document.getElementById(STYLE_ID)) {
                const mount = document.head || document.documentElement;
                if (mount) {
                    const style = document.createElement('style');
                    style.id = STYLE_ID;
                    style.textContent = 'video[autoplay][muted]:not([controls])::-webkit-media-controls-start-playback-button { display: none !important; opacity: 0 !important; pointer-events: none !important; }';
                    mount.appendChild(style);
                }
            }
            const videos = document.querySelectorAll('video[autoplay]');
            for (const v of videos) {
                const isMuted = v.muted || v.defaultMuted || v.hasAttribute('muted');
                if (isMuted && !v.controls && v.paused && !v.ended) {
                    try { v.play().catch(() => {}); } catch (_) {}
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
            self?.webView.setAllMediaPlaybackSuspended(suspended, completionHandler: nil)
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

    /// Delegates experimental WebKit SPI preference updates to the isolated `WebKitSPI` module.
    public func applyExperimentalSettings(_ settings: ExperimentalEngineSettings) {
        webView.isInspectable = settings.enableWebInspector
        WebKitSPI.applyLivePreferences(to: webView, settings: settings)
    }

    /// Delegates background animation freeze & optional deep page suspend to `WebKitSPI`.
    /// `isAudible` carries BrowserStore's grace-aware audible judgment so Deep Page Suspend
    /// honors the same exemption as every other power-saving path.
    public func setBackgroundPowerState(_ isBackground: Bool, settings: ExperimentalEngineSettings, isAudible: Bool = false) {
        WebKitSPI.setBackgroundState(isBackground: isBackground, for: webView, settings: settings, isAudible: isAudible)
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

// MARK: - WKNavigationDelegate

extension ManagedWebTab: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        runtime.blockedCount = 0
        runtime.hasLoginInput = false
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onDidFinishLoad?(tabID, webView.url)
        resumeMutedAutoplayVideosIfNeeded()
        scheduleSettledSnapshotCapture()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Recover automatically when WebContent terminates so pages don't stay frozen and unclickable (#36).
        WebKitSPI.ensureResumed(webView) { [weak webView] in
            webView?.reload()
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A superseded navigation reports NSURLErrorCancelled while the replacement
        // load is still in flight; that is not a settled page, so don't end the
        // display hold for it.
        if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled { return }
        onDidFailLoad?(tabID)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled { return }
        onDidFailLoad?(tabID)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // Middle-click or Cmd-click opens link in a new tab
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url {
            let flags = navigationAction.modifierFlags
            if flags.contains(.command) || navigationAction.buttonNumber == 2 {
                onOpenNewTab?(url, spaceID)
                decisionHandler(.cancel)
                return
            }
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            captureCurrentPageSnapshotIfReady()
        }
        decisionHandler(.allow)
    }
}

// MARK: - WKUIDelegate

extension ManagedWebTab: WKUIDelegate {
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            onOpenNewTab?(url, spaceID)
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        if let openPanelPresenter {
            openPanelPresenter(parameters, completionHandler)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.resolvesAliases = true
        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in
                let urls = (response == .OK) ? panel.urls : nil
                Task { @MainActor in
                    completionHandler(urls)
                }
            }
        } else {
            completionHandler(nil)
        }
    }

    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.prompt)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Arch"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window = webView.window {
            alert.beginSheetModal(for: window) { _ in
                Task { @MainActor in
                    completionHandler()
                }
            }
        } else {
            completionHandler()
        }
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Arch"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if let window = webView.window {
            alert.beginSheetModal(for: window) { response in
                let accepted = (response == .alertFirstButtonReturn)
                Task { @MainActor in
                    completionHandler(accepted)
                }
            }
        } else {
            completionHandler(false)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension ManagedWebTab: WKScriptMessageHandler {

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "archAdBlock",
           let body = message.body as? [String: Any],
           let count = body["blocked"] as? Int {
            runtime.blockedCount = count
            return
        }

        if message.name == "archFavicon",
           let body = message.body as? [String: Any],
           let rawHost = body["host"] as? String,
           let href = body["href"] as? String,
           let url = URL(string: href),
           let normalized = URLResolver.normalizeHost(rawHost) {
            FaviconCache.shared.registerLiveIconURL(url, forHost: normalized)
            onFaviconChanged?(tabID, url.absoluteString)
            return
        }

        if message.name == "archWebAuthn",
           let body = message.body as? [String: Any],
           let action = body["action"] as? String,
           let reqId = body["requestId"] as? String,
           let origin = body["origin"] as? String,
           let rpId = body["rpId"] as? String,
           let challenge = body["challenge"] as? String {
            if action == "create" {
                let req = WebAuthnCreateRequest(
                    id: reqId,
                    tabID: tabID,
                    origin: origin,
                    rpId: rpId,
                    rpName: (body["rpName"] as? String) ?? rpId,
                    challengeBase64URL: challenge,
                    userIdBase64URL: (body["userId"] as? String) ?? "",
                    userName: (body["userName"] as? String) ?? "",
                    userDisplayName: (body["userDisplayName"] as? String) ?? ""
                )
                onWebAuthnCreate?(req)
            } else if action == "get" {
                let req = WebAuthnGetRequest(
                    id: reqId,
                    tabID: tabID,
                    origin: origin,
                    rpId: rpId,
                    challengeBase64URL: challenge,
                    allowCredentialIDs: (body["allowCredentials"] as? [String]) ?? []
                )
                onWebAuthnGet?(req)
            }
            return
        }

        if message.name == "archAutofill",
           let body = message.body as? [String: Any],
           let action = body["action"] as? String {
            if action == "loginFormPresence", let present = body["hasLoginForm"] as? Bool {
                if runtime.hasLoginInput != present {
                    runtime.hasLoginInput = present
                }
                return
            }
            if action == "credentialsSubmitted",
               let url = body["url"] as? String,
               let host = body["host"] as? String,
               let password = body["password"] as? String {
                let title = (body["title"] as? String) ?? host
                let username = (body["username"] as? String) ?? ""
                onCredentialsSubmitted?(url, host, title, username, password)
            }
        }
    }
}
