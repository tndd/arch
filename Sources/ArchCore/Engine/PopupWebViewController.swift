import AppKit
import Foundation
@preconcurrency import WebKit

/// 直近の Cmd+クリック / 中クリック / Cmd+Return 操作をウィンドウ単位で記録するトラッカー。
/// React / Primer 等が JS の `window.open(url, '_blank')` や `window.location` で遷移すると
/// WebKit が `WKNavigationAction.modifierFlags` や `buttonNumber` を落とすため、
/// AppKit 側の実イベントからバックグラウンドタブ起動意図を確実に引き継ぐ。
@MainActor
public final class BackgroundOpenGestureTracker {
    public static let shared = BackgroundOpenGestureTracker()
    public static let defaultGestureWindow: Duration = .milliseconds(900)

    private var lastGestureByWindow: [ObjectIdentifier: ContinuousClock.Instant] = [:]
    private var lastFallbackGesture: ContinuousClock.Instant?

    public init() {}

    public static func isBackgroundOpenEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.type {
        case .leftMouseDown, .leftMouseUp:
            return flags.contains(.command)
        case .otherMouseDown, .otherMouseUp:
            return event.buttonNumber == 2
        case .keyDown:
            return flags.contains(.command) && (event.keyCode == 36 || event.keyCode == 76)
        default:
            return false
        }
    }

    public static func isPlainLeftMouseDown(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown
            && !event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
    }

    public func recordGesture(inWindow window: NSWindow?, at now: ContinuousClock.Instant = .now) {
        if let window {
            lastGestureByWindow[ObjectIdentifier(window)] = now
        } else {
            lastFallbackGesture = now
        }
    }

    public func clearGesture(inWindow window: NSWindow?) {
        if let window {
            lastGestureByWindow.removeValue(forKey: ObjectIdentifier(window))
        } else {
            lastFallbackGesture = nil
        }
    }

    public func hasRecentGesture(
        inWindow window: NSWindow?,
        within duration: Duration = defaultGestureWindow,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        if let window, let timestamp = lastGestureByWindow[ObjectIdentifier(window)] {
            if now - timestamp <= duration {
                return true
            }
            lastGestureByWindow.removeValue(forKey: ObjectIdentifier(window))
        }
        if let timestamp = lastFallbackGesture {
            if now - timestamp <= duration {
                return true
            }
            lastFallbackGesture = nil
        }
        return false
    }

    public func consumeGesture(inWindow window: NSWindow?) {
        clearGesture(inWindow: window)
        lastFallbackGesture = nil
    }
}

/// `const w = window.open('', '_blank'); w.location = url;` のように空 URL で新規ウィンドウを開き
/// 直後に遷移先 URL を設定するサイトで、可視のポップアップウィンドウを出さずに最初の http/https URL
/// だけを捕捉してバックグラウンドタブへ振り替えるためのヘッドレス一時 WKWebView。
@MainActor
internal final class BackgroundTabRedirectCapture: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    private var isFinished: Bool = false
    private var timeoutTask: Task<Void, Never>?
    private let onCaptureURL: (URL) -> Void
    private let onFinish: (BackgroundTabRedirectCapture) -> Void

    init(
        configuration: WKWebViewConfiguration,
        timeout: Duration = .seconds(3),
        onCaptureURL: @escaping (URL) -> Void,
        onFinish: @escaping (BackgroundTabRedirectCapture) -> Void
    ) {
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        self.onCaptureURL = onCaptureURL
        self.onFinish = onFinish
        super.init()
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self
        self.timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            self.finish()
        }
    }

    func finish() {
        guard !isFinished else { return }
        isFinished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        WebKitSPI.performSafely("bgCapture.stopLoading") {
            webView.stopLoading()
        }
        onFinish(self)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            decisionHandler(.cancel)
            let callback = onCaptureURL
            finish()
            callback(url)
            return
        }
        decisionHandler(.allow)
    }

    func webViewDidClose(_ webView: WKWebView) {
        finish()
    }
}

/// Hosts a child `WKWebView` created via `WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:)`.
/// Keeping the WebKit-supplied `WKWebViewConfiguration` inside a dedicated child `NSWindow`
/// preserves `window.opener`, `window.postMessage`, session cookies, and `window.close()` —
/// all of which are required by popup-based OAuth flows such as Google Sign-In (`accounts.google.com/gsi/transform`, #68).
@MainActor
public final class PopupWebViewController: NSObject, NSWindowDelegate {
    public let webView: WKWebView
    public let window: NSWindow
    public var jsPromptPresenter: (@MainActor (_ prompt: String, _ defaultText: String?, _ host: String?) async -> String?)?
    public var httpAuthPresenter: (@MainActor (_ host: String, _ realm: String?, _ previousFailureCount: Int) async -> HTTPAuthCredentials?)?
    internal var onCreateChildWindow: ((WKWebViewConfiguration, WKWindowFeatures) -> WKWebView?)?
    internal var onDownloadCreated: ((WKDownload, URL?) -> Void)?
    internal var openPanelPresenter: (@MainActor (WKOpenPanelParameters, @escaping @MainActor @Sendable ([URL]?) -> Void) -> Void)?
    private var titleObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var isClosed: Bool = false
    private let onOpenNewTab: ((URL) -> Void)?
    private let onOpenBackgroundTab: ((URL) -> Void)?
    private let onClose: (PopupWebViewController) -> Void

    public static let defaultWidth: CGFloat = 520
    public static let defaultHeight: CGFloat = 680

    public init(
        configuration: WKWebViewConfiguration,
        parentWindow: NSWindow?,
        windowFeatures: WKWindowFeatures,
        isInspectable: Bool,
        presentWindow: Bool = true,
        onOpenNewTab: ((URL) -> Void)? = nil,
        onOpenBackgroundTab: ((URL) -> Void)? = nil,
        onClose: @escaping (PopupWebViewController) -> Void
    ) {
        self.onOpenNewTab = onOpenNewTab
        self.onOpenBackgroundTab = onOpenBackgroundTab
        self.onClose = onClose

        let requestedWidth = windowFeatures.width.map { CGFloat($0.doubleValue) }.flatMap { $0 > 0 ? $0 : nil }
        let requestedHeight = windowFeatures.height.map { CGFloat($0.doubleValue) }.flatMap { $0 > 0 ? $0 : nil }
        let width = min(1200, max(360, requestedWidth ?? Self.defaultWidth))
        let height = min(960, max(420, requestedHeight ?? Self.defaultHeight))
        let contentRect = NSRect(x: 0, y: 0, width: width, height: height)

        let popupWebView = ArchWebView(frame: contentRect, configuration: configuration)
        WebKitSPI.disableAutomaticTextSubstitutions(on: popupWebView)
        popupWebView.allowsBackForwardNavigationGestures = true
        popupWebView.isInspectable = isInspectable
        self.webView = popupWebView

        let popupWindow = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        popupWindow.isReleasedWhenClosed = false
        popupWindow.title = "Arch"
        popupWindow.contentView = popupWebView
        popupWindow.contentMinSize = NSSize(width: 320, height: 360)
        self.window = popupWindow

        super.init()

        popupWebView.navigationDelegate = self
        popupWebView.uiDelegate = self
        popupWindow.delegate = self

        titleObservation = popupWebView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self, weak wv] in
                guard let self, !self.isClosed, let wv else { return }
                let nextTitle = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                self.window.title = nextTitle.isEmpty ? "Arch" : nextTitle
            }
        }

        // 子窓にはアドレス欄がない。題名は偽装できるので、接続先を必ず見せる。
        urlObservation = popupWebView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
            MainActor.assumeIsolated {
                self?.window.subtitle = Self.addressLabel(for: wv.url)
            }
        }

        if let parentWindow {
            let parentFrame = parentWindow.frame
            let originX = parentFrame.midX - (width / 2)
            let originY = parentFrame.midY - (height / 2)
            popupWindow.setFrameOrigin(NSPoint(x: originX, y: originY))
        } else {
            popupWindow.center()
        }

        if presentWindow {
            popupWindow.makeKeyAndOrderFront(nil)
            NSApp?.activate(ignoringOtherApps: true)
        }
    }

    internal static func addressLabel(for url: URL?) -> String {
        guard let url, let host = url.host, !host.isEmpty else { return "" }
        return url.scheme?.lowercased() == "https" ? host : L10n.tr("\(host) — 保護されていない通信")
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        titleObservation?.invalidate()
        titleObservation = nil
        urlObservation?.invalidate()
        urlObservation = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        WebKitSPI.performSafely("popup.stopLoading") {
            webView.stopLoading()
        }
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        onClose(self)
    }

    public func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        titleObservation?.invalidate()
        titleObservation = nil
        urlObservation?.invalidate()
        urlObservation = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        WebKitSPI.performSafely("popup.stopLoading") {
            webView.stopLoading()
        }
        window.delegate = nil
        onClose(self)
    }

    /// Decides whether a `createWebViewWith` request must be hosted in a real popup window
    /// (preserving `window.opener` / `postMessage` / `window.close()`) vs opened as a sidebar tab.
    public static func shouldOpenInPopupWindow(
        navigationType: WKNavigationType,
        requestURL: URL?,
        hasExplicitWidth: Bool,
        hasExplicitHeight: Bool,
        opensInBackgroundTab: Bool = false
    ) -> Bool {
        if opensInBackgroundTab,
           let url = requestURL,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return false
        }
        if hasExplicitWidth || hasExplicitHeight {
            return true
        }
        guard let url = requestURL else {
            return true
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme.isEmpty || scheme == "about" || scheme == "javascript" {
            return true
        }
        return navigationType != .linkActivated
    }

    public static func isBackgroundTabOpenAction(
        _ navigationAction: WKNavigationAction,
        hasRecentBackgroundGesture: Bool = false,
        currentEvent: NSEvent? = nil,
        liveModifierFlags: NSEvent.ModifierFlags? = nil
    ) -> Bool {
        if navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2 {
            return true
        }
        if hasRecentBackgroundGesture {
            return true
        }
        if let currentEvent, BackgroundOpenGestureTracker.isBackgroundOpenEvent(currentEvent) {
            return true
        }
        if let liveModifierFlags,
           liveModifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            return true
        }
        return false
    }

    public static func shouldOpenInPopupWindow(
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures,
        opensInBackgroundTab: Bool? = nil
    ) -> Bool {
        let hasWidth = (windowFeatures.width?.doubleValue ?? 0) > 0
        let hasHeight = (windowFeatures.height?.doubleValue ?? 0) > 0
        return shouldOpenInPopupWindow(
            navigationType: navigationAction.navigationType,
            requestURL: navigationAction.request.url,
            hasExplicitWidth: hasWidth,
            hasExplicitHeight: hasHeight,
            opensInBackgroundTab: opensInBackgroundTab ?? isBackgroundTabOpenAction(navigationAction)
        )
    }
}

extension PopupWebViewController: WKNavigationDelegate {
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if let url = navigationAction.request.url, ExternalLinkOpener.isExternal(url) {
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame?.isMainFrame != false {
                ExternalLinkOpener.shared.request(url, from: webView.url, in: window)
            }
            return
        }
        let hasRecentGesture = BackgroundOpenGestureTracker.shared.hasRecentGesture(inWindow: webView.window)
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           Self.isBackgroundTabOpenAction(
               navigationAction,
               hasRecentBackgroundGesture: hasRecentGesture,
               currentEvent: NSApp?.currentEvent
           ) {
            BackgroundOpenGestureTracker.shared.consumeGesture(inWindow: webView.window)
            (onOpenBackgroundTab ?? onOpenNewTab)?(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")
        let isDownload = BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: navigationResponse.canShowMIMEType,
            isForMainFrame: navigationResponse.isForMainFrame,
            contentDisposition: disposition,
            mimeType: navigationResponse.response.mimeType
        )
        decisionHandler(isDownload ? .download : .allow)
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        onDownloadCreated?(download, navigationAction.request.url)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        onDownloadCreated?(download, navigationResponse.response.url)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        WebKitSPI.ensureResumed(webView) { [weak webView] in
            webView?.reload()
        }
    }

    public func webView(
        _ webView: WKWebView,
        respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await WebDialogPresenter.resolveAuthChallenge(
            challenge,
            in: window,
            customPresenter: httpAuthPresenter
        )
    }
}

extension PopupWebViewController: WKUIDelegate {
    public func webViewDidClose(_ webView: WKWebView) {
        close()
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, ExternalLinkOpener.isExternal(url) {
            ExternalLinkOpener.shared.request(url, from: webView.url, in: window)
            return nil
        }
        let webURL = navigationAction.request.url.flatMap { url -> URL? in
            let scheme = url.scheme?.lowercased()
            return scheme == "http" || scheme == "https" ? url : nil
        }
        let hasRecentGesture = BackgroundOpenGestureTracker.shared.hasRecentGesture(inWindow: webView.window)
        let liveFlags: NSEvent.ModifierFlags? = (webView.window != nil && (NSApp?.isActive ?? false))
            ? NSEvent.modifierFlags
            : nil
        if let webURL, Self.isBackgroundTabOpenAction(
            navigationAction,
            hasRecentBackgroundGesture: hasRecentGesture,
            currentEvent: NSApp?.currentEvent,
            liveModifierFlags: liveFlags
        ) {
            BackgroundOpenGestureTracker.shared.consumeGesture(inWindow: webView.window)
            (onOpenBackgroundTab ?? onOpenNewTab)?(webURL)
            return nil
        }
        if Self.shouldOpenInPopupWindow(
            for: navigationAction,
            windowFeatures: windowFeatures,
            opensInBackgroundTab: false
        ), let child = onCreateChildWindow?(configuration, windowFeatures) {
            return child
        }
        if let webURL {
            onOpenNewTab?(webURL)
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
        WebDialogPresenter.presentOpenPanel(parameters, in: window, completionHandler: completionHandler)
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
        initiatedByFrame frame: WKFrameInfo
    ) async {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Arch"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        _ = await alert.beginSheetModal(for: window)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Arch"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let response = await alert.beginSheetModal(for: window)
        return response == .alertFirstButtonReturn
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let host = frame.request.url?.host
        if let jsPromptPresenter {
            return await jsPromptPresenter(prompt, defaultText, host)
        }
        return await WebDialogPresenter.presentJavaScriptPrompt(
            prompt: prompt,
            defaultText: defaultText,
            host: host,
            in: window
        )
    }
}
