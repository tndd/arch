import AppKit
import Foundation
@preconcurrency import WebKit

// MARK: - WKNavigationDelegate

extension ManagedWebTab: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
        runtime.blockedCount = 0
        runtime.hasLoginInput = false
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
        onDidCommitNavigation?(tabID, webView.url)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        markInitialLoadSettled()
        onDidFinishLoad?(tabID, webView.url)
        resumeMutedAutoplayVideosIfNeeded()
        scheduleSettledSnapshotCapture()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onWebProcessTerminated?(tabID, webView.url)
        // Recover automatically when WebContent terminates so pages don't stay frozen and unclickable (#36).
        WebKitSPI.ensureResumed(webView) { [weak webView] in
            webView?.reload()
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(webView: webView, error: error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(webView: webView, error: error)
    }

    private func handleNavigationFailure(webView: WKWebView, error: Error) {
        // A superseded navigation reports NSURLErrorCancelled while the replacement load is in
        // flight. If no replacement load starts within 350ms (e.g. SPA/OAuth cancel), settle
        // anyway so Display Hold can never stay stuck forever.
        if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled {
            guard !hasSettledInitialLoad else { return }
            cancelledLoadRecoveryTask?.cancel()
            cancelledLoadRecoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, !self.hasSettledInitialLoad else { return }
                if !self.webView.isLoading {
                    self.markInitialLoadSettled()
                    self.onDidFailLoad?(self.tabID)
                }
            }
            return
        }
        let nsError = error as NSError
        onDidFailLoadWithError?(tabID, webView.url, "\(nsError.domain)(\(nsError.code)): \(nsError.localizedDescription)")
        markInitialLoadSettled()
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
        if PopupWebViewController.shouldOpenInPopupWindow(
            for: navigationAction,
            windowFeatures: windowFeatures
        ) {
            let popup = PopupWebViewController(
                configuration: configuration,
                parentWindow: webView.window,
                windowFeatures: windowFeatures,
                isInspectable: webView.isInspectable,
                presentWindow: presentPopupsVisibly,
                onOpenNewTab: { [weak self] url in
                    guard let self else { return }
                    self.onOpenNewTab?(url, self.spaceID)
                },
                onClose: { [weak self] closing in
                    self?.openPopups.removeAll { $0 === closing }
                }
            )
            openPopups.append(popup)
            return popup.webView
        }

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
        initiatedByFrame frame: WKFrameInfo
    ) async {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "Arch"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window = webView.window {
            _ = await alert.beginSheetModal(for: window)
        }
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
        if let window = webView.window {
            let response = await alert.beginSheetModal(for: window)
            return response == .alertFirstButtonReturn
        }
        return false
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
