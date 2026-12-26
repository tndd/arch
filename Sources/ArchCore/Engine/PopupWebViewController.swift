import AppKit
import Foundation
@preconcurrency import WebKit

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
    private var titleObservation: NSKeyValueObservation?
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

        let popupWebView = WKWebView(frame: contentRect, configuration: configuration)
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

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        titleObservation?.invalidate()
        titleObservation = nil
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

    public static func isBackgroundTabOpenAction(_ navigationAction: WKNavigationAction) -> Bool {
        navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2
    }

    public static func shouldOpenInPopupWindow(
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> Bool {
        let hasWidth = (windowFeatures.width?.doubleValue ?? 0) > 0
        let hasHeight = (windowFeatures.height?.doubleValue ?? 0) > 0
        return shouldOpenInPopupWindow(
            navigationType: navigationAction.navigationType,
            requestURL: navigationAction.request.url,
            hasExplicitWidth: hasWidth,
            hasExplicitHeight: hasHeight,
            opensInBackgroundTab: isBackgroundTabOpenAction(navigationAction)
        )
    }
}

extension PopupWebViewController: WKNavigationDelegate {
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           Self.isBackgroundTabOpenAction(navigationAction) {
            (onOpenBackgroundTab ?? onOpenNewTab)?(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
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
        if let url = navigationAction.request.url,
           url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" {
            if Self.isBackgroundTabOpenAction(navigationAction) {
                (onOpenBackgroundTab ?? onOpenNewTab)?(url)
            } else {
                onOpenNewTab?(url)
            }
        }
        return nil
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
