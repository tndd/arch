import AppKit
import Foundation
@preconcurrency import WebKit

// MARK: - WKNavigationDelegate

extension ManagedWebTab: WKNavigationDelegate {
    // ページが使わなかった横スクロール。戻る / 進むに引き取る (`SnapSwipe.swift`)。
    @objc(_webView:didNotHandleWheelEvent:)
    func wheelEventNotHandled(_ view: WKWebView, event: NSEvent) {
        (view as? ArchWebView)?.snapSwipe.pageDidNotUse(event)
    }

    // WebKitが実際にロードを止めた通知のみ。Cookie遮断やCSS適用と区別する。
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func contentRuleAction(_ view: WKWebView, identifier: String, action: NSObject, url: URL) {
        guard view === webView, latestExperimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive,
              WebKitSPI.getBool(on: action, selectorName: "blockedLoad", defaultValue: false) else { return }
        blockedLoads += 1
        guard blockedLoads <= 5 || blockedLoads.nonzeroBitCount == 1 else { return }
        let scope = url.host == view.url?.host ? "sameHost" : "otherHost"
        onTransportEvent?("resourceBlocked", "count=\(blockedLoads) \(scope)")
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        retryController.onProvisionalNavigationStarted()
        runtime.isPlayingVideo = false
        runtime.isVideoPausedByVisibility = false
        onBackgroundVideoRemoved?()
        blockedLoads = 0
        runtime.blockedCount = 0
        runtime.hasLoginInput = false
        recordInitialLoadMilestone("didStartProvisional", url: webView.url)
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        retryController.onNavigationCommitted()
        geminiWebChannelBridge?.cancelAll()
        runtime.loadError = nil
        pendingMainRequest = nil
        failedGET = nil
        let committedHost = webView.url?.host?.lowercased()
        if let committedHost,
           let previousHost = lastCommittedHost,
           previousHost != committedHost,
           hasSettledInitialLoad,
           crossHostProtectionResetCount < 2,
           let startedAt = initialLoadStartedAt,
           ContinuousClock.now - startedAt < .seconds(20) {
            resetInitialLoadProtectionForCrossHostTransition()
        }
        if let committedHost {
            lastCommittedHost = committedHost
        }
        recordInitialLoadMilestone("didCommit", url: webView.url)
        onDidCommitNavigation?(tabID, webView.url)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        retryController.cancelPendingTasks()
        runtime.loadError = nil
        let wasUnsettled = !hasSettledInitialLoad
        markInitialLoadSettled()
        if wasUnsettled {
            recordInitialLoadMilestone("didFinish", url: webView.url)
        }
        onDidFinishLoad?(tabID, webView.url)
        resumeMutedAutoplayVideosIfNeeded()
        scheduleSettledSnapshotCapture()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onBackgroundVideoRemoved?()
        onWebProcessTerminated?(tabID, webView.url)
        let now = ContinuousClock.now
        if let lastProcessRecovery, now - lastProcessRecovery < .seconds(60) {
            runtime.loadError = TabLoadError(
                url: webView.url ?? runtime.url, domain: WKError.errorDomain,
                code: WKError.webContentProcessTerminated.rawValue,
                title: L10n.tr("ページの処理が繰り返し停止しました"),
                message: L10n.tr("自動再読み込みを停止しました。再読み込みで復旧を試せます。"),
                technicalDetail: "WebContent process terminated twice within 60s",
                iconName: "exclamationmark.triangle"
            )
            return
        }
        lastProcessRecovery = now
        // Recover automatically when WebContent terminates so pages don't stay frozen and unclickable (#36).
        WebKitSPI.ensureResumed(webView) { [weak webView] in
            webView?.reload()
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(webView: webView, error: error, isProvisional: true)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(webView: webView, error: error, isProvisional: false)
    }

    /// Returns true when a cold-start provisional load error is a transient timeout/connection drop
    /// that warrants one automatic retry while WebKit's persistent networking/storage processes spin up (#90).
    public static func isTransientColdStartLoadError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return nsError.code == NSURLErrorTimedOut || nsError.code == NSURLErrorNetworkConnectionLost
    }

    private func handleNavigationFailure(webView: WKWebView, error: Error, isProvisional: Bool = false) {
        // 一時的なプロキシ 503 を自動再試行するために policy cancel した場合、
        // 直後の WebKitErrorDomain(102) / NSURLErrorCancelled で失敗確定やエラー表示を行わない (#130)。
        if retryController.hasPendingTransientProxyRetry {
            let nsErr = error as NSError
            if (nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102)
                || (nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
                return
            }
        }

        // A superseded navigation reports NSURLErrorCancelled while the replacement load is in
        // flight. If no replacement load starts within 350ms (e.g. SPA/OAuth cancel), settle
        // anyway so Display Hold can never stay stuck forever.
        if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled {
            guard !hasSettledInitialLoad else { return }
            retryController.scheduleCancelledLoadRecovery { [weak self] in
                guard let self, !self.hasSettledInitialLoad else { return }
                if !self.webView.isLoading {
                    self.markInitialLoadSettled()
                    self.onDidFailLoad?(self.tabID)
                }
            }
            return
        }

        // Cold-start transient timeout recovery (#90): retry once automatically before surfacing failure.
        if isProvisional,
           !hasSettledInitialLoad,
           Self.isTransientColdStartLoadError(error),
           (pendingMainRequest?.httpMethod ?? "GET") == "GET",
           let retryURL = pendingMainRequest?.url ?? initialRequestURL ?? webView.url,
           let attempt = retryController.scheduleColdStartRetry(action: { [weak self] in
               guard let self, !self.hasSettledInitialLoad else { return }
               WebKitSPI.ensureResumed(self.webView) { [weak self] in
                   self?.webView.load(URLRequest(url: retryURL))
               }
           }) {
            let nsError = error as NSError
            onDidFailLoadWithError?(tabID, retryURL, "autoRetry\(attempt) \(nsError.domain)(\(nsError.code)): \(nsError.localizedDescription)")
            return
        }

        let nsError = error as NSError
        let failingURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? pendingMainRequest?.url
            ?? webView.url
            ?? runtime.url
            ?? initialRequestURL
        if let loadError = TabLoadError.from(error, failingURL: failingURL) {
            failedGET = nil
            if isProvisional, pendingMainRequest?.httpMethod == "GET",
               let url = pendingMainRequest?.url, Self.isWebNavigationURL(url) {
                failedGET = url
            }
            runtime.loadError = loadError
        }
        onDidFailLoadWithError?(tabID, failingURL, "\(nsError.domain)(\(nsError.code)): \(nsError.localizedDescription)")
        markInitialLoadSettled()
        onDidFailLoad?(tabID)
    }

    internal static func isWebNavigationURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    internal func hasRecentBackgroundOpenGesture() -> Bool {
        if let archWebView = webView as? ArchWebView {
            return archWebView.hasRecentBackgroundOpenGesture()
        }
        return BackgroundOpenGestureTracker.shared.hasRecentGesture(inWindow: webView.window)
    }

    internal func consumeBackgroundOpenGesture() {
        if let archWebView = webView as? ArchWebView {
            archWebView.consumeBackgroundOpenGesture()
        } else {
            BackgroundOpenGestureTracker.shared.consumeGesture(inWindow: webView.window)
        }
    }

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
            // 埋め込み枠が自動で起動を試みるものは無視し、クリックか本体の移動だけを扱う。
            if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame?.isMainFrame != false {
                ExternalLinkOpener.shared.request(url, from: webView.url, in: webView.window)
            }
            return
        }
        // Cmd+クリック / 中クリックはポップアップやアクティブ切替を行わずバックグラウンドタブで開く
        if let url = navigationAction.request.url,
           Self.isWebNavigationURL(url) {
            let hasRecentGesture = hasRecentBackgroundOpenGesture()
            let directBackgroundAction = PopupWebViewController.isBackgroundTabOpenAction(
                navigationAction,
                currentEvent: NSApp?.currentEvent
            )
            if navigationAction.navigationType == .linkActivated,
               (directBackgroundAction || hasRecentGesture) {
                consumeBackgroundOpenGesture()
                (onOpenBackgroundTab ?? onOpenNewTab)?(url, spaceID)
                decisionHandler(.cancel)
                return
            }
            // GitHub の Switch repository 等の React / Primer コンポーネントが
            // Cmd+クリック / 中クリック時に JS で window.location 遷移する場合も捕捉する
            if navigationAction.navigationType == .other,
               navigationAction.targetFrame?.isMainFrame == true,
               (directBackgroundAction || hasRecentGesture),
               url != webView.url {
                consumeBackgroundOpenGesture()
                (onOpenBackgroundTab ?? onOpenNewTab)?(url, spaceID)
                decisionHandler(.cancel)
                return
            }
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            let request = navigationAction.request
            // ボディ・Cookieなどは再送用に保持しない。
            pendingMainRequest = request.url.map { url in
                var metadata = URLRequest(url: url)
                metadata.httpMethod = request.httpMethod
                return metadata
            }
            captureCurrentPageSnapshotIfReady()
        }
        decisionHandler(.allow)
    }

    /// Meta `fwdproxy` / Proxygen 等の上流プロキシが一時的な接続タイムアウトで返した
    /// `HTTP 503`（`AsyncSocketException: timed out to start connect` 等）かを判定する (#130)。
    internal static func isRetryableTransientProxyGatewayResponse(_ response: HTTPURLResponse) -> Bool {
        guard response.statusCode == 503 || response.statusCode == 502 || response.statusCode == 504 else {
            return false
        }
        let fbErrorFrom = response.value(forHTTPHeaderField: "x-fb-error-from")?.lowercased() ?? ""
        if fbErrorFrom.contains("fwdproxy") || fbErrorFrom.contains("proxygen") {
            return true
        }
        let proxyStatus = response.value(forHTTPHeaderField: "proxy-status")?.lowercased() ?? ""
        if proxyStatus.contains("destination_unavailable")
            || proxyStatus.contains("connection_timeout")
            || proxyStatus.contains("http_request_error") {
            return true
        }
        if response.statusCode == 503,
           response.value(forHTTPHeaderField: "Retry-After") == nil,
           let host = response.url?.host?.lowercased(),
           host == "muse.ai" || host.hasSuffix(".muse.ai") {
            return true
        }
        return false
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let httpResponse = navigationResponse.response as? HTTPURLResponse
        if navigationResponse.isForMainFrame,
           let httpResponse,
           Self.isRetryableTransientProxyGatewayResponse(httpResponse),
           (pendingMainRequest?.httpMethod ?? "GET") == "GET",
           let retryURL = httpResponse.url ?? pendingMainRequest?.url,
           Self.isWebNavigationURL(retryURL),
           let attempt = retryController.scheduleTransientProxyRetry(action: { [weak self] in
               guard let self else { return }
               WebKitSPI.ensureResumed(self.webView) { [weak self] in
                   self?.webView.load(URLRequest(url: retryURL))
               }
           }) {
            let source = httpResponse.value(forHTTPHeaderField: "x-fb-error-from") ?? "proxy"
            onDidFailLoadWithError?(tabID, retryURL, "autoRetry\(attempt) HTTP \(httpResponse.statusCode) (\(source))")
            decisionHandler(.cancel)
            return
        }
        let contentDisposition = httpResponse?.value(forHTTPHeaderField: "Content-Disposition")
        if BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: navigationResponse.canShowMIMEType,
            isForMainFrame: navigationResponse.isForMainFrame,
            contentDisposition: contentDisposition,
            mimeType: navigationResponse.response.mimeType
        ) {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        onDownloadCreated?(download, navigationAction.request.url)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        onDownloadCreated?(download, navigationResponse.response.url)
    }

    public func webView(
        _ webView: WKWebView,
        respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await WebDialogPresenter.resolveAuthChallenge(
            challenge,
            in: webView.window,
            customPresenter: httpAuthPresenter
        )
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
        if let url = navigationAction.request.url, ExternalLinkOpener.isExternal(url) {
            ExternalLinkOpener.shared.request(url, from: webView.url, in: webView.window)
            return nil
        }
        let hasRecentGesture = hasRecentBackgroundOpenGesture()
        let liveFlags: NSEvent.ModifierFlags? = (webView.window != nil && (NSApp?.isActive ?? false))
            ? NSEvent.modifierFlags
            : nil
        let opensInBackground = PopupWebViewController.isBackgroundTabOpenAction(
            navigationAction,
            hasRecentBackgroundGesture: hasRecentGesture,
            currentEvent: NSApp?.currentEvent,
            liveModifierFlags: liveFlags
        )

        if opensInBackground {
            consumeBackgroundOpenGesture()
            if let url = navigationAction.request.url,
               Self.isWebNavigationURL(url) {
                (onOpenBackgroundTab ?? onOpenNewTab)?(url, spaceID)
                return nil
            }
            // `window.open('', '_blank')` + `w.location = url` 等の二段階遷移でも
            // ポップアップウィンドウを出さずにバックグラウンドタブで開く
            let capture = BackgroundTabRedirectCapture(
                configuration: configuration,
                onCaptureURL: { [weak self] capturedURL in
                    guard let self else { return }
                    (self.onOpenBackgroundTab ?? self.onOpenNewTab)?(capturedURL, self.spaceID)
                },
                onFinish: { [weak self] finished in
                    self?.pendingBackgroundTabCaptures.removeAll { $0 === finished }
                }
            )
            pendingBackgroundTabCaptures.append(capture)
            return capture.webView
        }

        if PopupWebViewController.shouldOpenInPopupWindow(
            for: navigationAction,
            windowFeatures: windowFeatures,
            opensInBackgroundTab: false
        ) {
            return makePopup(configuration: configuration, opener: webView, windowFeatures: windowFeatures)
        }

        // Web ページからローカルファイルなどを新しいタブで開かせない。
        if let url = navigationAction.request.url,
           Self.isWebNavigationURL(url) || (url.isFileURL && webView.url?.isFileURL == true) {
            onOpenNewTab?(url, spaceID)
        }
        return nil
    }

    /// 子窓を作る。子窓からさらに開いた窓も同じ扱いにして `window.opener` を保つ (#179)。
    private func makePopup(
        configuration: WKWebViewConfiguration,
        opener: WKWebView,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView {
        let popup = PopupWebViewController(
            configuration: configuration,
            parentWindow: opener.window,
            windowFeatures: windowFeatures,
            isInspectable: opener.isInspectable,
            presentWindow: presentPopupsVisibly,
            onOpenNewTab: { [weak self] url in
                guard let self else { return }
                self.onOpenNewTab?(url, self.spaceID)
            },
            onOpenBackgroundTab: { [weak self] url in
                guard let self else { return }
                (self.onOpenBackgroundTab ?? self.onOpenNewTab)?(url, self.spaceID)
            },
            onClose: { [weak self] closing in
                self?.openPopups.removeAll { $0 === closing }
            }
        )
        popup.onCreateChildWindow = { [weak self, weak popup] configuration, features in
            guard let self, let popup else { return nil }
            return self.makePopup(configuration: configuration, opener: popup.webView, windowFeatures: features)
        }
        popup.onDownloadCreated = { [weak self] download, url in
            self?.onDownloadCreated?(download, url)
        }
        popup.openPanelPresenter = openPanelPresenter
        openPopups.append(popup)
        return popup.webView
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
        WebDialogPresenter.presentOpenPanel(parameters, in: webView.window, completionHandler: completionHandler)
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
            in: webView.window
        )
    }
}

// MARK: - WKScriptMessageHandler

extension ManagedWebTab: WKScriptMessageHandler {

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 子窓はスクリプトの受け口を共有する。子窓の表示状態でこのタブを書き換えない (#179)。
        let childWebView = message.webView.flatMap { $0 === webView ? nil : $0 }
        if childWebView != nil {
            let isSharedRequest = message.name == "archWebAuthn"
                || (message.name == "archAutofill"
                    && (message.body as? [String: Any])?["action"] as? String == "credentialsSubmitted")
            guard isSharedRequest else { return }
        }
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

        if message.name == "archMedia", message.frameInfo.isMainFrame,
           let body = message.body as? [String: Any], let measurement = VideoMeasurement(body) {
            if body["zoomOrigin"] as? Bool == true {
                (webView as? ArchWebView)?.videoFullscreenZoom.remember(measurement, in: webView)
                return
            }
            videoMeasurement = measurement
            onVideoMeasurement?()
            return
        }
        if message.name == "archMedia",
           let body = message.body as? [String: Any],
           let playing = body["playing"] as? Bool {
            if message.frameInfo.isMainFrame {
                runtime.isPlayingVideo = body["video"] as? Bool ?? false
                runtime.isVideoPausedByVisibility = body["hiddenPaused"] as? Bool ?? false
                if body["removed"] as? Bool == true { onBackgroundVideoRemoved?() }
            }
            refreshAudioPlaybackState(domHint: playing)
            return
        }

        if message.name == "archWebAuthn",
           let body = message.body as? [String: Any],
           let action = body["action"] as? String,
           let reqId = body["requestId"] as? String,
           let rpId = body["rpId"] as? String,
           let challenge = body["challenge"] as? String {
            let source = childWebView ?? webView
            // ページが申告した接続元は偽装できる。WebKit が持つ値で確かめ、合わない依頼は署名しない。
            // `fallback` を返すと WebKit 自身の検証に委ねられる。
            guard message.frameInfo.isMainFrame,
                  let origin = WebAuthnOriginPolicy.origin(of: message.frameInfo),
                  WebAuthnOriginPolicy.isAllowed(rpId: rpId, forOrigin: origin),
                  webAuthnSources[reqId] == nil else {
                sendWebAuthnResult(requestId: reqId, resultJSON: #"{"fallback":true}"#, to: source)
                return
            }
            registerWebAuthnRequest(reqId, origin: origin, from: source)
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

        if message.name == "archNWStream",
           let body = message.body as? [String: Any] {
            geminiWebChannelBridge?.handleScriptMessage(body, isMainFrame: message.frameInfo.isMainFrame)
            return
        }

        if message.name == "archDiag",
           let body = message.body as? [String: Any],
           let kind = body["kind"] as? String,
           let msg = body["message"] as? String {
            if kind == "responseTiming" {
                if message.frameInfo.isMainFrame { onTransportEvent?(kind, msg) }
                return
            }
            let vis = (body["visibility"] as? String) ?? ""
            let rs = (body["readyState"] as? String) ?? ""
            onClientError?(tabID, webView.url ?? runtime.url, "\(kind) vis=\(vis) ready=\(rs): \(msg)")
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
               message.frameInfo.isMainFrame,
               let url = body["url"] as? String,
               let password = body["password"] as? String {
                let host = message.frameInfo.securityOrigin.host
                guard !host.isEmpty else { return }
                let title = (body["title"] as? String) ?? host
                let username = (body["username"] as? String) ?? ""
                onCredentialsSubmitted?(url, host, title, username, password)
            }
        }
    }
}
