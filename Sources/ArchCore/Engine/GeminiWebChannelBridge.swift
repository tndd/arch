import Foundation
@preconcurrency import WebKit

/// TCP/QUIC チャンク境界で分断されたマルチバイト UTF-8 文字（日本語・絵文字等）を
/// 文字化けさせずに段階デコードするヘルパー。
internal struct UTF8StreamDecoder: Sendable {
    private var pending = Data()

    mutating func decode(chunk: Data) -> String {
        guard !chunk.isEmpty else { return "" }
        pending.append(chunk)
        let incompleteTail = Self.incompleteTrailingByteCount(in: pending)
        let validCount = pending.count - incompleteTail
        guard validCount > 0 else { return "" }
        let validSlice = pending.prefix(validCount)
        let text = String(decoding: validSlice, as: UTF8.self)
        if incompleteTail > 0 {
            pending = Data(pending.suffix(incompleteTail))
        } else {
            pending.removeAll(keepingCapacity: true)
        }
        return text
    }

    mutating func flush() -> String {
        guard !pending.isEmpty else { return "" }
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: false)
        return text
    }

    private static func incompleteTrailingByteCount(in data: Data) -> Int {
        let count = data.count
        guard count > 0 else { return 0 }
        let maxLookback = min(3, count)
        for offset in 1...maxLookback {
            let byte = data[data.index(data.endIndex, offsetBy: -offset)]
            if (byte & 0xC0) == 0x80 {
                continue
            }
            let expectedLength: Int
            if (byte & 0x80) == 0x00 {
                expectedLength = 1
            } else if (byte & 0xE0) == 0xC0 {
                expectedLength = 2
            } else if (byte & 0xF0) == 0xE0 {
                expectedLength = 3
            } else if (byte & 0xF8) == 0xF0 {
                expectedLength = 4
            } else {
                return 0
            }
            return offset < expectedLength ? offset : 0
        }
        return 0
    }
}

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

    // MARK: - Injected UserScripts (.defaultClient relay & .page XHR shim)

    /// `.defaultClient` ワールド用リレー（`window.webkit` を `.page` へ露出させずに双方向中継する）。
    public static func clientRelayScriptSource(
        channelToken: String,
        allowAnyOriginForTesting: Bool = false
    ) -> String {
        let reqEvent = "__arch_nws_req_\(channelToken)"
        let resEvent = "__arch_nws_res_\(channelToken)"
        let hostGuard = allowAnyOriginForTesting
            ? ""
            : "if (location.hostname !== 'gemini.google.com' || location.protocol !== 'https:') return;"
        return """
        (() => {
            \(hostGuard)
            if (window.__archNWStreamRelayInstalled) return;
            window.__archNWStreamRelayInstalled = true;
            const REQ_EV = \(String(reflecting: reqEvent));
            const RES_EV = \(String(reflecting: resEvent));
            document.addEventListener(REQ_EV, (e) => {
                if (typeof e.detail !== 'string') return;
                try {
                    const msg = JSON.parse(e.detail);
                    window.webkit?.messageHandlers?.archNWStream?.postMessage(msg);
                } catch (_) {}
            });
            window.__archNWStreamRecvBatch = (items) => {
                if (!Array.isArray(items)) return;
                for (let i = 0; i < items.length; i++) {
                    const raw = items[i];
                    if (typeof raw !== 'string') continue;
                    document.dispatchEvent(new CustomEvent(RES_EV, { detail: raw }));
                }
            };
        })();
        """
    }

    /// `.page` ワールド用 XHR シム（`geminiweb-pa.clients6.google.com` 宛て非同期テキスト XHR のみ
    /// ネイティブ `NWLoader` (`usesClassicLoadingMode = false`) へ中継する）。
    public static func pageWorldXHRShimSource(
        channelToken: String,
        targetHosts: [String] = ["geminiweb-pa.clients6.google.com"],
        allowAnyOriginForTesting: Bool = false
    ) -> String {
        let reqEvent = "__arch_nws_req_\(channelToken)"
        let resEvent = "__arch_nws_res_\(channelToken)"
        let hostGuard = allowAnyOriginForTesting
            ? ""
            : "if (location.hostname !== 'gemini.google.com' || location.protocol !== 'https:') return;"
        let schemeCheck = allowAnyOriginForTesting
            ? "(u.protocol === 'https:' || u.protocol === 'http:')"
            : "(u.protocol === 'https:')"
        let hostsJSON: String = {
            if let data = try? JSONSerialization.data(withJSONObject: targetHosts),
               let s = String(data: data, encoding: .utf8) {
                return s
            }
            return #"["geminiweb-pa.clients6.google.com"]"#
        }()
        return """
        (() => {
            \(hostGuard)
            if (window.__archNWStreamShimInstalled) return;
            window.__archNWStreamShimInstalled = true;
            const REQ_EV = \(String(reflecting: reqEvent));
            const RES_EV = \(String(reflecting: resEvent));
            const TARGET_HOSTS = new Set(\(hostsJSON));
            const proto = XMLHttpRequest.prototype;
            const origOpen = proto.open;
            const origSetHeader = proto.setRequestHeader;
            const origSend = proto.send;
            const origAbort = proto.abort;
            const origGetHeader = proto.getResponseHeader;
            const origGetAllHeaders = proto.getAllResponseHeaders;

            const descReadyState = Object.getOwnPropertyDescriptor(proto, 'readyState');
            const descStatus = Object.getOwnPropertyDescriptor(proto, 'status');
            const descStatusText = Object.getOwnPropertyDescriptor(proto, 'statusText');
            const descResponseText = Object.getOwnPropertyDescriptor(proto, 'responseText');
            const descResponse = Object.getOwnPropertyDescriptor(proto, 'response');
            const descResponseURL = Object.getOwnPropertyDescriptor(proto, 'responseURL');

            const states = new WeakMap();
            const activeByID = new Map();
            let seq = 0;

            function post(msg) {
                document.dispatchEvent(new CustomEvent(REQ_EV, { detail: JSON.stringify(msg) }));
            }

            function resolveTargetURL(raw) {
                try {
                    const u = new URL(String(raw), location.href);
                    if (!\(schemeCheck)) return null;
                    if (!TARGET_HOSTS.has(u.hostname.toLowerCase())) return null;
                    return u.href;
                } catch (_) {
                    return null;
                }
            }

            function defineGetter(name, origDesc, readManaged) {
                if (!origDesc || !origDesc.configurable) return;
                Object.defineProperty(proto, name, {
                    configurable: true,
                    enumerable: origDesc.enumerable,
                    get: function() {
                        const st = states.get(this);
                        if (st && st.managed) return readManaged(st);
                        return origDesc.get.call(this);
                    }
                });
            }

            defineGetter('readyState', descReadyState, st => st.readyState);
            defineGetter('status', descStatus, st => st.status);
            defineGetter('statusText', descStatusText, st => st.statusText);
            defineGetter('responseText', descResponseText, st => st.responseText);
            defineGetter('response', descResponse, st => st.responseText);
            defineGetter('responseURL', descResponseURL, st => st.responseURL);

            proto.open = function(method, url, asyncFlag) {
                const isAsync = asyncFlag === undefined ? true : Boolean(asyncFlag);
                const resolved = isAsync ? resolveTargetURL(url) : null;
                const prev = states.get(this);
                if (prev && prev.managed && prev.id && activeByID.has(prev.id)) {
                    activeByID.delete(prev.id);
                    post({ op: 'abort', id: prev.id });
                }
                states.set(this, {
                    managed: false,
                    eligibleURL: resolved,
                    method: String(method || 'GET').toUpperCase(),
                    async: isAsync,
                    headers: [],
                    id: null,
                    readyState: 1,
                    status: 0,
                    statusText: '',
                    responseText: '',
                    responseURL: resolved || '',
                    headersMap: Object.create(null),
                    rawHeaders: '',
                    loadedBytes: 0
                });
                return origOpen.apply(this, arguments);
            };

            proto.setRequestHeader = function(name, value) {
                const st = states.get(this);
                if (st && st.eligibleURL) {
                    st.headers.push([String(name), String(value)]);
                }
                return origSetHeader.apply(this, arguments);
            };

            proto.send = function(body) {
                const st = states.get(this);
                const rt = this.responseType;
                const bodySupported = body === undefined || body === null || typeof body === 'string' || (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams);
                if (!st || !st.eligibleURL || !st.async || (rt !== '' && rt !== 'text') || !bodySupported) {
                    if (st && st.eligibleURL) {
                        const bodyType = body === undefined ? 'undefined'
                            : body === null ? 'null'
                            : (body && body.constructor && body.constructor.name) ? String(body.constructor.name) : typeof body;
                        post({ op: 'bypass', method: st.method, rt: String(rt || 'empty'), bodyType });
                    }
                    return origSend.apply(this, arguments);
                }
                const id = String(++seq);
                st.managed = true;
                st.id = id;
                st.readyState = 1;
                st.status = 0;
                st.statusText = '';
                st.responseText = '';
                st.responseURL = st.eligibleURL;
                st.headersMap = Object.create(null);
                st.rawHeaders = '';
                st.loadedBytes = 0;
                activeByID.set(id, { xhr: this, st });

                let bodyText = null;
                if (typeof body === 'string') {
                    bodyText = body;
                    if (!st.headers.some(h => h[0].toLowerCase() === 'content-type')) {
                        st.headers.push(['Content-Type', 'text/plain;charset=UTF-8']);
                    }
                } else if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
                    bodyText = body.toString();
                    if (!st.headers.some(h => h[0].toLowerCase() === 'content-type')) {
                        st.headers.push(['Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8']);
                    }
                }

                this.dispatchEvent(new ProgressEvent('loadstart', { loaded: 0, total: 0, lengthComputable: false }));
                post({
                    op: 'start',
                    id,
                    method: st.method,
                    url: st.eligibleURL,
                    headers: st.headers,
                    body: bodyText,
                    withCredentials: Boolean(this.withCredentials),
                    timeoutMs: Number(this.timeout) || 0
                });
            };

            proto.abort = function() {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origAbort.apply(this, arguments);
                }
                if (st.id && activeByID.has(st.id)) {
                    const id = st.id;
                    activeByID.delete(id);
                    post({ op: 'abort', id });
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    this.dispatchEvent(new Event('readystatechange'));
                    this.dispatchEvent(new ProgressEvent('abort', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    this.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                }
            };

            proto.getResponseHeader = function(name) {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origGetHeader.apply(this, arguments);
                }
                if (st.readyState < 2 || !name) return null;
                const val = st.headersMap[String(name).toLowerCase()];
                return val === undefined ? null : val;
            };

            proto.getAllResponseHeaders = function() {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origGetAllHeaders.apply(this, arguments);
                }
                return st.readyState < 2 ? '' : st.rawHeaders;
            };

            document.addEventListener(RES_EV, (e) => {
                if (typeof e.detail !== 'string') return;
                let msg;
                try { msg = JSON.parse(e.detail); } catch (_) { return; }
                const entry = activeByID.get(msg.id);
                if (!entry) return;
                const { xhr, st } = entry;
                if (msg.type === 'headers') {
                    st.status = Number(msg.status) || 0;
                    st.statusText = String(msg.statusText || '');
                    st.responseURL = String(msg.url || st.eligibleURL);
                    st.headersMap = Object.assign(Object.create(null), msg.headers || {});
                    st.rawHeaders = String(msg.rawHeaders || '');
                    st.readyState = 2;
                    xhr.dispatchEvent(new Event('readystatechange'));
                } else if (msg.type === 'chunk') {
                    st.responseText += String(msg.text || '');
                    st.loadedBytes += Number(msg.bytes) || 0;
                    st.readyState = 3;
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('progress', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                } else if (msg.type === 'done') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('load', { loaded: st.loadedBytes, total: st.loadedBytes, lengthComputable: true }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: st.loadedBytes, lengthComputable: true }));
                } else if (msg.type === 'timeout') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('timeout', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                } else if (msg.type === 'error') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('error', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                }
            });

            window.addEventListener('pagehide', () => {
                if (activeByID.size > 0) {
                    activeByID.clear();
                    post({ op: 'abortAll' });
                }
            });
        })();
        """
    }
}
