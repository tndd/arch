import Foundation
@preconcurrency import WebKit

/// macOS 15 の `WKWebView`（旧 `CFNetwork` クラシックローダー固定）上で発生する
/// Gemini WebChannel（`geminiweb-pa.clients6.google.com`）の長期 XHR ストリーム滞留（25秒／60秒停止, #110）を
/// 解消するため、Safari と同じ最新 `Network.framework` スタック（`URLSessionConfiguration.usesClassicLoadingMode = false`）
/// で対象 XHR のみをストリーミング中継するブリッジ。
///
/// - セキュリティ／分離:
///   - `gemini.google.com`（HTTPS メインフレーム）から `https://geminiweb-pa.clients6.google.com/...` 宛ての
///     非同期テキスト XHR にのみ限定して作動する。
///   - `WKContentWorld.defaultClient` のメッセージハンドラのみを使用し、`.page` ワールドへ `window.webkit` を露出しない。
///   - Cookie はタブ自身の `WKWebsiteDataStore.httpCookieStore` から都度取得し、`URLSessionConfiguration.ephemeral`
///     （独自 Cookie ストア・ディスクキャッシュなし）で実行するため、スペース間のプロファイル分離を維持する。
@MainActor
internal final class GeminiWebChannelBridge {
    private static let defaultAllowedHosts: Set<String> = [
        "geminiweb-pa.clients6.google.com"
    ]

    private struct ActiveStream {
        let requestID: String
        let task: URLSessionDataTask
        let startedAt: ContinuousClock.Instant
        let url: URL
        var decoder = UTF8StreamDecoder()
        var timeoutTask: Task<Void, Never>?
        var didReceiveHeaders = false
        var ttfbMs: Int?
        var chunkCount = 0
        var totalBytes = 0
        var protocolName: String?
        var abortedByClient = false
        var timedOut = false
    }

    private final class SessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var bridge: GeminiWebChannelBridge?

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let taskID = dataTask.taskIdentifier
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let statusText = http.map { HTTPURLResponse.localizedString(forStatusCode: $0.statusCode) } ?? "OK"
            let responseURL = response.url
            var stringHeaders: [String: String] = [:]
            if let fields = http?.allHeaderFields {
                for (k, v) in fields {
                    let key = String(describing: k)
                    let val = String(describing: v)
                    stringHeaders[key] = val
                }
            }
            completionHandler(.allow)
            DispatchQueue.main.async { [weak bridge] in
                MainActor.assumeIsolated {
                    bridge?.handleHeaders(
                        taskID: taskID,
                        status: status,
                        statusText: statusText,
                        url: responseURL,
                        allHeaders: stringHeaders
                    )
                }
            }
        }

        /// Cookie を付けた要求なので、許可した宛先の外へは転送させない。
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let from = task.originalRequest?.url, to = request.url
            let isSameTarget = from?.scheme == to?.scheme && from?.host == to?.host && from?.port == to?.port
            completionHandler(isSameTarget ? request : nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let taskID = dataTask.taskIdentifier
            DispatchQueue.main.async { [weak bridge] in
                MainActor.assumeIsolated {
                    bridge?.handleData(taskID: taskID, data: data)
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let taskID = task.taskIdentifier
            let proto = metrics.transactionMetrics.last?.networkProtocolName
            DispatchQueue.main.async { [weak bridge] in
                MainActor.assumeIsolated {
                    bridge?.handleMetrics(taskID: taskID, protocolName: proto)
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let taskID = task.taskIdentifier
            let nsErr = error as NSError?
            let errDomain = nsErr?.domain
            let errCode = nsErr?.code
            DispatchQueue.main.async { [weak bridge] in
                MainActor.assumeIsolated {
                    bridge?.handleComplete(taskID: taskID, errorDomain: errDomain, errorCode: errCode)
                }
            }
        }
    }

    private weak var webView: WKWebView?
    private let sessionDelegate = SessionDelegate()
    private let session: URLSession
    private var streamsByRequestID: [String: ActiveStream] = [:]
    private var pendingStartIDs: Set<String> = []
    private var requestIDByTaskID: [Int: String] = [:]
    private var pendingDispatchPayloads: [String] = []
    private var isDispatchingToWebView = false
    private var isInvalidated = false

    /// 診断セッション中のみ `ManagedWebTab.onTransportEvent` へ数値・プロトコル情報を渡すフック。
    internal var onDiagnosticEvent: ((String) -> Void)?

    /// テスト用の上書き（本番は nil / false）。
    internal var allowedHostsForTesting: Set<String>?
    internal var allowHTTPForTesting: Bool = false

    internal init(webView: WKWebView) {
        self.webView = webView
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        // macOS 15.4+ 公開プロパティ: Safari と同じ Network.framework ローダー（NWLoader）を有効化する (#110)。
        // Xcode 16.0〜16.2 SDK（CI 環境等）でもコンパイルできるようセレクタ確認経由で設定する。
        if config.responds(to: NSSelectorFromString("setUsesClassicLoadingMode:")) {
            config.setValue(false, forKey: "usesClassicLoadingMode")
        }
        let queue = OperationQueue()
        queue.name = "dev.arch.browser.gemini-webchannel-bridge"
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: queue)
        self.sessionDelegate.bridge = self
    }

    internal func invalidate() {
        isInvalidated = true
        cancelAll()
        pendingDispatchPayloads.removeAll()
        session.invalidateAndCancel()
    }

    internal func cancelAll() {
        pendingStartIDs.removeAll()
        let active = Array(streamsByRequestID.values)
        streamsByRequestID.removeAll()
        requestIDByTaskID.removeAll()
        for stream in active {
            stream.timeoutTask?.cancel()
            stream.task.cancel()
        }
    }

    // MARK: - Script Message Entrypoint (called from WKScriptMessageHandler in .defaultClient)

    internal func handleScriptMessage(_ body: [String: Any], isMainFrame: Bool) {
        guard !isInvalidated, isMainFrame, let webView else { return }
        if !allowHTTPForTesting {
            guard webView.url?.host?.lowercased() == "gemini.google.com",
                  webView.url?.scheme?.lowercased() == "https" else {
                return
            }
        }
        guard let op = body["op"] as? String else { return }
        switch op {
        case "abortAll":
            cancelAll()
        case "abort":
            guard let id = body["id"] as? String else { return }
            abortStream(requestID: id)
        case "bypass":
            let method = Self.cleanToken(body["method"] as? String ?? "unknown", maxLen: 12)
            let rt = Self.cleanToken(body["rt"] as? String ?? "empty", maxLen: 16)
            let bodyType = Self.cleanToken(body["bodyType"] as? String ?? "none", maxLen: 20)
            onDiagnosticEvent?("nwStreamBypass method=\(method) rt=\(rt) body=\(bodyType)")
        case "start":
            guard let id = body["id"] as? String,
                  let method = body["method"] as? String,
                  let urlString = body["url"] as? String,
                  let url = URL(string: urlString) else {
                return
            }
            let headers = body["headers"] as? [[String]] ?? []
            let bodyString = body["body"] as? String
            let withCredentials = body["withCredentials"] as? Bool ?? true
            let timeoutMs = body["timeoutMs"] as? Int ?? 0
            startStream(
                requestID: id,
                method: method,
                url: url,
                headers: headers,
                bodyString: bodyString,
                withCredentials: withCredentials,
                timeoutMs: timeoutMs
            )
        default:
            break
        }
    }

    // MARK: - Stream Lifecycle

    private func isTargetURLAllowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else {
            return false
        }
        if allowHTTPForTesting {
            guard scheme == "https" || scheme == "http" else { return false }
        } else {
            guard scheme == "https" else { return false }
        }
        let allowed = allowedHostsForTesting ?? Self.defaultAllowedHosts
        return allowed.contains(host)
    }

    private func startStream(
        requestID: String,
        method: String,
        url: URL,
        headers: [[String]],
        bodyString: String?,
        withCredentials: Bool,
        timeoutMs: Int
    ) {
        guard isTargetURLAllowed(url), let webView else {
            enqueueToPage(["type": "error", "id": requestID])
            return
        }
        // 既存 ID の衝突があれば先に掃除する
        abortStream(requestID: requestID)
        pendingStartIDs.insert(requestID)

        let pageOrigin: String = {
            if let pageURL = webView.url, let scheme = pageURL.scheme, let host = pageURL.host {
                if let port = pageURL.port {
                    return "\(scheme)://\(host):\(port)"
                }
                return "\(scheme)://\(host)"
            }
            return "https://gemini.google.com"
        }()

        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        Task { @MainActor [weak self] in
            guard let self, !self.isInvalidated, self.pendingStartIDs.contains(requestID) else { return }
            var cookieHeader: String?
            var matchedCookieCount = 0
            if withCredentials {
                let allCookies = await cookieStore.allCookies()
                let matched = Self.matchingCookies(from: allCookies, for: url, now: Date())
                matchedCookieCount = matched.count
                if !matched.isEmpty {
                    cookieHeader = HTTPCookie.requestHeaderFields(with: matched)["Cookie"]
                }
            }
            guard !self.isInvalidated, self.pendingStartIDs.remove(requestID) != nil else { return }

            var request = URLRequest(url: url)
            request.httpMethod = method.uppercased()
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            request.setValue(MediaCompatibility.safariCompatibleUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(pageOrigin, forHTTPHeaderField: "Origin")
            request.setValue(pageOrigin + "/", forHTTPHeaderField: "Referer")

            // XHR の setRequestHeader 仕様に従い、同一ヘッダ名は ", " で結合する
            var mergedHeaders: [String: (originalName: String, value: String)] = [:]
            for pair in headers where pair.count == 2 {
                let name = pair[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = name.lowercased()
                guard !name.isEmpty, lower != "cookie", lower != "host", lower != "origin", lower != "referer" else {
                    continue
                }
                if let existing = mergedHeaders[lower] {
                    mergedHeaders[lower] = (existing.originalName, existing.value + ", " + pair[1])
                } else {
                    mergedHeaders[lower] = (name, pair[1])
                }
            }
            for (_, entry) in mergedHeaders {
                request.setValue(entry.value, forHTTPHeaderField: entry.originalName)
            }
            if let cookieHeader, !cookieHeader.isEmpty {
                request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            if let bodyString {
                request.httpBody = Data(bodyString.utf8)
            }

            let task = self.session.dataTask(with: request)
            var stream = ActiveStream(
                requestID: requestID,
                task: task,
                startedAt: ContinuousClock.now,
                url: url
            )
            if timeoutMs > 0 {
                stream.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(timeoutMs))
                    guard !Task.isCancelled else { return }
                    self?.timeoutStream(requestID: requestID)
                }
            }
            self.streamsByRequestID[requestID] = stream
            self.requestIDByTaskID[task.taskIdentifier] = requestID
            let classicFlag: Int = {
                if self.session.configuration.responds(to: NSSelectorFromString("usesClassicLoadingMode")),
                   let val = self.session.configuration.value(forKey: "usesClassicLoadingMode") as? Bool {
                    return val ? 1 : 0
                }
                return -1
            }()
            self.onDiagnosticEvent?(
                "nwStreamStart id=\(requestID) method=\(Self.cleanToken(method, maxLen: 12)) wc=\(withCredentials ? 1 : 0) cookies=\(matchedCookieCount) bodyBytes=\(request.httpBody?.count ?? 0) classic=\(classicFlag)"
            )
            task.resume()
        }
    }

    private func abortStream(requestID: String) {
        pendingStartIDs.remove(requestID)
        guard var stream = streamsByRequestID.removeValue(forKey: requestID) else { return }
        requestIDByTaskID.removeValue(forKey: stream.task.taskIdentifier)
        stream.abortedByClient = true
        stream.timeoutTask?.cancel()
        stream.task.cancel()
        let elapsed = Self.elapsedMs(since: stream.startedAt)
        onDiagnosticEvent?(
            "nwStreamAbort id=\(requestID) ms=\(elapsed) chunks=\(stream.chunkCount) bytes=\(stream.totalBytes)"
        )
    }

    private func timeoutStream(requestID: String) {
        guard var stream = streamsByRequestID.removeValue(forKey: requestID) else { return }
        requestIDByTaskID.removeValue(forKey: stream.task.taskIdentifier)
        stream.timedOut = true
        stream.timeoutTask?.cancel()
        stream.task.cancel()
        enqueueToPage(["type": "timeout", "id": requestID])
        let elapsed = Self.elapsedMs(since: stream.startedAt)
        onDiagnosticEvent?(
            "nwStreamTimeout id=\(requestID) ms=\(elapsed) chunks=\(stream.chunkCount) bytes=\(stream.totalBytes)"
        )
    }

    // MARK: - URLSession Delegate Handlers (@MainActor, strict FIFO)

    private func handleHeaders(
        taskID: Int,
        status: Int,
        statusText: String,
        url: URL?,
        allHeaders: [String: String]
    ) {
        guard let requestID = requestIDByTaskID[taskID],
              var stream = streamsByRequestID[requestID] else { return }
        let ttfb = Self.elapsedMs(since: stream.startedAt)
        stream.didReceiveHeaders = true
        stream.ttfbMs = ttfb
        streamsByRequestID[requestID] = stream

        // Set-Cookie があれば当該タブの WKHTTPCookieStore へ同期する
        if let webView, let responseURL = url ?? Optional(stream.url) {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: allHeaders, for: responseURL)
            if !cookies.isEmpty {
                let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
                for cookie in cookies {
                    cookieStore.setCookie(cookie)
                }
            }
        }

        // XHR 仕様に従い Set-Cookie 系は JS へ露出しない
        var jsHeaders: [String: String] = [:]
        var rawLines: [String] = []
        for (key, value) in allHeaders {
            let lower = key.lowercased()
            if lower == "set-cookie" || lower == "set-cookie2" { continue }
            jsHeaders[lower] = value
            rawLines.append("\(lower): \(value)")
        }
        rawLines.sort()
        let rawHeaders = rawLines.isEmpty ? "" : rawLines.joined(separator: "\r\n") + "\r\n"

        enqueueToPage([
            "type": "headers",
            "id": requestID,
            "status": status,
            "statusText": statusText,
            "url": (url ?? stream.url).absoluteString,
            "headers": jsHeaders,
            "rawHeaders": rawHeaders
        ])
        let ce = Self.cleanToken(jsHeaders["content-encoding"] ?? "none", maxLen: 16)
        onDiagnosticEvent?(
            "nwStreamHeaders id=\(requestID) status=\(status) ttfbMs=\(ttfb) ce=\(ce)"
        )
    }

    private func handleData(taskID: Int, data: Data) {
        guard let requestID = requestIDByTaskID[taskID],
              var stream = streamsByRequestID[requestID] else { return }
        stream.chunkCount += 1
        stream.totalBytes += data.count
        let text = stream.decoder.decode(chunk: data)
        streamsByRequestID[requestID] = stream
        guard !text.isEmpty else { return }
        enqueueToPage([
            "type": "chunk",
            "id": requestID,
            "text": text,
            "bytes": data.count
        ])
        if stream.chunkCount <= 8 || stream.chunkCount.nonzeroBitCount == 1 {
            let elapsed = Self.elapsedMs(since: stream.startedAt)
            onDiagnosticEvent?(
                "nwStreamChunk id=\(requestID) ms=\(elapsed) n=\(stream.chunkCount) bytes=\(data.count)"
            )
        }
    }

    private func handleMetrics(taskID: Int, protocolName: String?) {
        guard let requestID = requestIDByTaskID[taskID],
              var stream = streamsByRequestID[requestID] else { return }
        stream.protocolName = protocolName
        streamsByRequestID[requestID] = stream
    }

    private func handleComplete(taskID: Int, errorDomain: String?, errorCode: Int?) {
        guard let requestID = requestIDByTaskID.removeValue(forKey: taskID),
              var stream = streamsByRequestID.removeValue(forKey: requestID) else { return }
        stream.timeoutTask?.cancel()
        let remaining = stream.decoder.flush()
        if !remaining.isEmpty {
            enqueueToPage([
                "type": "chunk",
                "id": requestID,
                "text": remaining,
                "bytes": remaining.utf8.count
            ])
        }
        let elapsed = Self.elapsedMs(since: stream.startedAt)
        let proto = stream.protocolName.map { " proto=\($0)" } ?? ""
        if let errorDomain, let errorCode {
            if errorDomain == NSURLErrorDomain && errorCode == NSURLErrorTimedOut {
                enqueueToPage(["type": "timeout", "id": requestID])
            } else if !(errorDomain == NSURLErrorDomain && errorCode == NSURLErrorCancelled) {
                enqueueToPage(["type": "error", "id": requestID])
            }
            onDiagnosticEvent?(
                "nwStreamEnd id=\(requestID) ms=\(elapsed) err=\(errorCode) chunks=\(stream.chunkCount) bytes=\(stream.totalBytes)\(proto)"
            )
        } else {
            enqueueToPage(["type": "done", "id": requestID])
            onDiagnosticEvent?(
                "nwStreamEnd id=\(requestID) ms=\(elapsed) ok=true ttfbMs=\(stream.ttfbMs ?? -1) chunks=\(stream.chunkCount) bytes=\(stream.totalBytes)\(proto)"
            )
        }
    }

    // MARK: - Ordered Delivery to WebView (.defaultClient -> .page)

    private func enqueueToPage(_ payload: [String: Any]) {
        guard !isInvalidated,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else { return }
        pendingDispatchPayloads.append(json)
        drainDispatchQueue()
    }

    private func drainDispatchQueue() {
        guard !isDispatchingToWebView, !isInvalidated, let webView else { return }
        guard !pendingDispatchPayloads.isEmpty else { return }
        // 休眠中に JavaScript を実行すると例外になる (#199)。溜めたまま、復帰後に送る。
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            WebKitSPI.performOrDeferUntilResumed(webView, key: "geminiBridge") { [weak self] in
                self?.drainDispatchQueue()
            }
            return
        }
        isDispatchingToWebView = true
        let batch = pendingDispatchPayloads
        pendingDispatchPayloads.removeAll(keepingCapacity: true)
        Task { @MainActor [weak self, weak webView] in
            if let webView {
                // Task が動くまでの間に休眠したら、順序を保って戻す。
                if WebKitSPI.isSuspendedOrSuspending(webView) {
                    self?.pendingDispatchPayloads.insert(contentsOf: batch, at: 0)
                    self?.isDispatchingToWebView = false
                    self?.drainDispatchQueue()
                    return
                }
                _ = try? await webView.callAsyncJavaScript(
                    "if (window.__archNWStreamRecvBatch) { window.__archNWStreamRecvBatch(items); }",
                    arguments: ["items": batch],
                    in: nil,
                    contentWorld: .defaultClient
                )
            }
            guard let self else { return }
            self.isDispatchingToWebView = false
            if !self.pendingDispatchPayloads.isEmpty {
                self.drainDispatchQueue()
            }
        }
    }

    // MARK: - Helpers

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let comps = (ContinuousClock.now - start).components
        return max(0, Int(comps.seconds * 1000) + Int(comps.attoseconds / 1_000_000_000_000_000))
    }

    private static func cleanToken(_ value: String, maxLen: Int) -> String {
        let filtered = value.lowercased().filter { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".")
        }
        return filtered.isEmpty ? "none" : String(filtered.prefix(maxLen))
    }

    internal static func matchingCookies(from cookies: [HTTPCookie], for url: URL, now: Date) -> [HTTPCookie] {
        guard let reqHost = url.host?.lowercased() else { return [] }
        let isHTTPS = url.scheme?.lowercased() == "https"
        let reqPath = url.path.isEmpty ? "/" : url.path
        return cookies.filter { cookie in
            if let expires = cookie.expiresDate, expires <= now {
                return false
            }
            if cookie.isSecure && !isHTTPS {
                return false
            }
            let cDomain = cookie.domain.lowercased()
            let domainMatches: Bool
            if cDomain.hasPrefix(".") {
                let bare = String(cDomain.dropFirst())
                domainMatches = (reqHost == bare) || reqHost.hasSuffix(cDomain)
            } else {
                domainMatches = (reqHost == cDomain)
            }
            guard domainMatches else { return false }
            let cPath = cookie.path.isEmpty ? "/" : cookie.path
            if cPath == "/" || reqPath == cPath {
                return true
            }
            if cPath.hasSuffix("/") {
                return reqPath.hasPrefix(cPath)
            }
            return reqPath.hasPrefix(cPath + "/")
        }
    }
}
