import AppKit
import Network
import SwiftUI
import Testing
import WebKit
@testable import ArchCore

@MainActor
@Suite(.serialized)
struct BrowserDiagnosticsTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func makeStore() -> BrowserStore {
        BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    }

    private func load(_ tab: ManagedWebTab, html: String = "<main>test</main>") async throws {
        var finished = false
        let previousOnDidFinish = tab.onDidFinishLoad
        tab.onDidFinishLoad = { id, url in
            previousOnDidFinish?(id, url)
            if url?.host == "gemini.google.com" {
                finished = true
            }
        }
        defer { tab.onDidFinishLoad = previousOnDidFinish }
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://gemini.google.com/app")!)
        for _ in 0..<200 where !finished { try await Task.sleep(for: .milliseconds(30)) }
        try #require(finished && tab.webView.url?.host == "gemini.google.com")
    }

    @Test func responseTracePreservesStreamAndRestoresPage() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "A", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }
        var events: [String] = []
        tab.onTransportEvent = { _, value in events.append(value) }
        try await load(tab)
        let web = tab.webView
        _ = try await web.evaluateJavaScript("""
        window.fetch = async () => new Response("private answer");
        window.savedFetch=window.fetch; window.savedXHR=XMLHttpRequest.prototype.send; true
        """)
        _ = try await web.callAsyncJavaScript(ResponseDiagnostics.bridge, arguments: [:], in: nil, contentWorld: .defaultClient)
        let started = try await web.evaluateJavaScript(ResponseDiagnostics.start)
        #expect(started as? Bool == true)
        let body = try await web.callAsyncJavaScript("""
        document.dispatchEvent(new CustomEvent('__archTiming',{detail:'private text'}));
        await fetch('/other');
        const r=await fetch('/example/StreamGenerate?secret=123');
        const reader=r.body.getReader(); let result='';
        for (;;) { const part=await reader.read(); if(part.done) break; result+=new TextDecoder().decode(part.value) }
        return result
        """, arguments: [:], in: nil, contentWorld: .page)
        #expect(body as? String == "private answer")
        for _ in 0..<30 where events.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(events.map { String($0.prefix(while: { $0 != " " })) } == ["startFetch","fetchReady","firstRead","complete"])
        #expect(events.first?.contains("kind=streamgen") == true)
        #expect(!events.joined().contains("private") && !events.joined().contains("secret"))

        // Gemini 現行 GraphQL (executeSubscription) と Oxygen WebChannel (geminiweb-pa.clients6.google.com) も捕捉し、秘密情報は漏らさない (#110)
        events.removeAll()
        _ = try await web.callAsyncJavaScript("""
        await fetch('/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeSubscription?secret=xyz');
        await fetch('https://geminiweb-pa.clients6.google.com/channel?secret=abc');
        return true
        """, arguments: [:], in: nil, contentWorld: .page)
        for _ in 0..<30 where events.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(events.contains { $0.hasPrefix("startFetch ") && $0.contains("kind=gqlsub") })
        #expect(events.contains { $0.hasPrefix("startFetch ") && $0.contains("kind=webchannel") })
        #expect(!events.joined().contains("secret"))

        let restored = try await web.evaluateJavaScript("""
        window[Symbol.for('Arch.ResponseTiming')]();
        window.fetch===window.savedFetch && XMLHttpRequest.prototype.send===window.savedXHR
        """)
        #expect(restored as? Bool == true)
    }

    @Test func resourceEventsAreBoundedAndPrivate() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title:"A",urlString:""), space:store.activeSpace,
                                configuration:TabEngineConfiguration(),autoStartLoad:false)
        defer { tab.teardown() }
        var events: [String] = []
        tab.onClientError = { _,_,detail in events.append(detail) }
        try await load(tab)
        _ = try await tab.webView.evaluateJavaScript("""
            for (let i=0; i<20; i++)
                window.dispatchEvent(new ErrorEvent('error',{message:'timeout private text'}));
            true
        """)
        for _ in 0..<60 where events.count < 13 { try await Task.sleep(for:.milliseconds(30)) }
        #expect(events.count == 13)
        #expect(events.last?.contains("omitted=8") == true)
        #expect(!events.joined().contains("private"))
        let observer = ResourceObserver()
        observer.tab = tab
        observer.beginDiagnostics()
        var native: [String] = []
        tab.onTransportEvent = { _,value in native.append(value) }
        let url = URL(string:"https://example.invalid/secret?private")!
        let response = HTTPURLResponse(url:url,statusCode:404,httpVersion:nil,
                                       headerFields:["Content-Type":"application/javascript"])
        observer.completed(tab.webView,info:NSObject(),error:nil,response:response)
        observer.completed(tab.webView,info:NSObject(),error:URLError(.timedOut) as NSError,response:nil)
        if !WebKitSPI.isSafeModeActive {
            #expect(native.first?.contains("http=404") == true)
            #expect(native.first?.contains("otherHost") == true)
            #expect(native.last?.contains("error=timeout") == true)
            #expect(!native.joined().contains("private"))
        }
    }

    @Test func diagnosticFilterBypassTemporarilyClearsAndRestoresRules() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let a = store.openTab(url: URL(string: "about:blank")!)
        let tab = store.ensureManagedTab(for: a, in: store.activeSpace)
        try await load(tab)

        store.startResponseTiming(bypassFilterForTab: true)
        #expect(store.responseTimingID == a.id)
        #expect(store.responseTimingFilterBypassedTabID == a.id)
        #expect(store.adBlockSettings.isEnabled == true)

        store.stopResponseTiming()
        #expect(store.responseTimingID == nil)
        #expect(store.responseTimingFilterBypassedTabID == nil)
        #expect(store.adBlockSettings.isEnabled == true)

        let events = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
            .flatMap { BehaviorLogReader.events(in: store.behaviorLogDirectory, dayStamp: $0) }
        #expect(events.contains { $0.kind == "responseTiming" && ($0.detail?.contains("diagnosticBypass=true") == true) })
        #expect(events.contains { $0.kind == "responseTiming" && ($0.detail?.contains("filterRestored=true") == true) })
        store.closeTab(a.id)
    }

    @Test func detailSessionStopsWhenLoggingIsDisabled() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let a = store.openTab(url: URL(string:"about:blank")!)
        let tab = store.ensureManagedTab(for:a,in:store.activeSpace)
        try await load(tab)
        store.startResponseTiming()
        #expect(store.responseTimingID == a.id)
        try await Task.sleep(for:.milliseconds(180))
        let running = try await tab.webView.evaluateJavaScript("typeof window[Symbol.for('Arch.ResponseTiming')]")
        #expect(running as? String == "function")
        store.updatePowerSettings { $0.behaviorLogEnabled = false }
        #expect(store.responseTimingID == nil && tab.resourceObserver == nil)
        let stopped = try await tab.webView.evaluateJavaScript("typeof window[Symbol.for('Arch.ResponseTiming')]")
        #expect(stopped as? String == "undefined")
        store.closeTab(a.id)
    }

    @Test func backgroundAttributionAndCloseCleanup() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let url = URL(string:"about:blank")!
        let a = store.openTab(url: url)
        let managed = store.ensureManagedTab(for: a, in: store.activeSpace)
        let b = store.openTab(url: url)
        #expect(store.activeTab?.id == b.id)
        let web = try #require(managed.webView as? ArchWebView)
        web.onPowerTransition?("spiSuspendStart","test")
        let folder = store.behaviorLogDirectory
        let events = BehaviorLogReader.availableDayStamps(in: folder).flatMap { BehaviorLogReader.events(in: folder, dayStamp: $0) }
        #expect(events.contains { $0.kind == "spiSuspendStart" && $0.tab == a.id.uuidString && $0.detail == "test" })
        for id in [a.id,b.id] {
            store.tabActivity[id].pendingNavigation = ("typed",Date())
            store.translator.detectedLanguages[id] = "en"
        }
        store.closeTab(a.id)
        #expect(store.tabActivity[a.id].pendingNavigation == nil)
        #expect(store.translator.detectedLanguages[a.id] == nil)
        #expect(store.tabActivity[b.id].pendingNavigation != nil)
        store.clearTodayTabs()
        #expect(store.tabActivity[b.id].pendingNavigation == nil)
        #expect(store.translator.detectedLanguages[b.id] == nil)
    }

    @Test func failedGETDoesNotUsePreviousPageOrReplayPOST() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title:"A",urlString:""), space:store.activeSpace,
                                configuration:TabEngineConfiguration(),autoStartLoad:false)
        defer { tab.teardown() }
        try await load(tab)
        let b = URL(string:"https://example.invalid/test")!
        let failure = NSError(domain:NSURLErrorDomain,code:NSURLErrorCannotFindHost,
                              userInfo:[NSURLErrorFailingURLErrorKey:b])
        var request = URLRequest(url:b)
        for method in ["POST","GET"] {
            request.httpMethod = method
            tab.pendingMainRequest = request
            tab.webView(tab.webView, didFailProvisionalNavigation:nil,withError:failure)
            #expect(tab.failedGET == (method == "GET" ? b : nil))
        }
        #expect(tab.webView.url != b)
    }

    private struct FolderFixture: View {
        let store: BrowserStore
        let folder: TabFolder
        @Namespace var ns
        @State var session = SidebarDragSession()
        var body: some View {
            FolderTreeView(store:store,dragSession:session,space:store.activeSpace,folder:folder,depth:0,fontSize:13,
                           iconSize:14,uiScale:1,sidebarWidth:220,palette:SidebarThemePalette(isDarkTheme:true),
                           tabFlightNamespace:ns)
            .frame(width:220)
        }
    }

    @Test func folderDoesNotExpandToFillRemainingSpace() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let folder = store.createFolder(name:"Folder")
        let url = URL(string:"about:blank")!
        let child = store.openTab(url:url, activate:false,folderID:folder.id)
        _ = store.openTab(url:url,activate:false)
        let host = NSHostingController(rootView: FolderFixture(store:store,folder:folder))
        let size = CGSize(width:220,height:650)
        let before = host.sizeThatFits(in:size).height
        store.clearTodayTabs()
        let after = host.sizeThatFits(in:size).height
        #expect(before > 35 && before < 160)
        #expect(abs(after-before)<1)
        #expect(store.activeSpace.tabs(inFolder:folder.id).map(\.id) == [child.id])
    }

    @Test func resourceObserverRecordsTTFBAndHostWithoutLeakingPath() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        final class FakeLoadInfo: NSObject {
            @objc let resourceLoadID: NSNumber
            init(_ id: UInt64) { self.resourceLoadID = NSNumber(value: id) }
        }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "A", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }
        try await load(tab)
        let observer = ResourceObserver()
        observer.tab = tab
        observer.beginDiagnostics()
        var native: [String] = []
        tab.onTransportEvent = { _, value in native.append(value) }

        let url = URL(string: "https://geminiweb-pa.clients6.google.com/channel/secret?prompt=private")!
        let info = FakeLoadInfo(42)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        observer.sent(tab.webView, info: info, request: URLRequest(url: url))
        try await Task.sleep(for: .milliseconds(25))
        observer.receivedResponse(tab.webView, info: info, response: response)
        try await Task.sleep(for: .milliseconds(25))
        observer.completed(tab.webView, info: info, error: nil, response: response)

        if !WebKitSPI.isSafeModeActive {
            let line = try #require(native.first)
            #expect(line.contains("otherHost"))
            #expect(line.contains("host=geminiweb-pa.clients6.google.com"))
            #expect(line.contains("ttfbMs="))
            #expect(line.contains("durationMs="))
            #expect(!line.contains("secret") && !line.contains("private") && !line.contains("channel"))
        }
    }

    @Test func dnsPrefetchingFeatureIsProbedAndApplied() {
        let entries = WebKitSPI.probeAllCapabilities()
        #expect(entries.contains { $0.symbol == "DNSPrefetchingEnabled" && $0.category == "Network" })
    }

    @Test func utf8StreamDecoderHandlesSplitMultibyteCharacters() {
        let original = "こんにちは世界🚀Arch!"
        let bytes = Array(original.utf8)
        // 1バイトずつ細切れにしても文字化けゼロで復元できること
        var decoder = UTF8StreamDecoder()
        var decoded = ""
        for b in bytes {
            decoded += decoder.decode(chunk: Data([b]))
        }
        decoded += decoder.flush()
        #expect(decoded == original)
    }

    @Test func geminiWebChannelBridgeCookieMatchingRespectsScope() throws {
        let now = Date()
        let url = URL(string: "https://geminiweb-pa.clients6.google.com/v1/channel")!
        let makeCookie: (String, String, String, Bool, Date?) -> HTTPCookie = { name, domain, path, secure, exp in
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: "v", .domain: domain, .path: path
            ]
            if secure { props[.secure] = "TRUE" }
            if let exp { props[.expires] = exp }
            return HTTPCookie(properties: props)!
        }
        let cookies = [
            makeCookie("dotGoogle", ".google.com", "/", true, now.addingTimeInterval(3600)),
            makeCookie("exactHost", "geminiweb-pa.clients6.google.com", "/v1", true, nil),
            makeCookie("wrongSubdomain", "gemini.google.com", "/", true, nil),
            makeCookie("expired", ".google.com", "/", true, now.addingTimeInterval(-10)),
            makeCookie("wrongPath", ".google.com", "/other", true, nil),
        ]
        let matched = GeminiWebChannelBridge.matchingCookies(from: cookies, for: url, now: now)
        #expect(Set(matched.map(\.name)) == Set(["dotGoogle", "exactHost"]))
    }

    @Test func geminiWebChannelBridgeStreamsHeadersBeforeBodyAndDecodesSplitUTF8() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. ヘッダ即送 → 450ms 後に日本語＋絵文字の途中バイト分割チャンクを送るローカル HTTP サーバー
        let listener = try NWListener(using: .tcp, on: .any)
        let serverQueue = DispatchQueue(label: "test.arch.nwstream")
        let fullMessage = "こんにちは世界🚀"
        let fullBytes = Array(fullMessage.utf8)
        let splitIndex = 4 // 「こ」(3B) + 「ん」の先頭1Bで意図的に分断する
        let part1 = Data(fullBytes[..<splitIndex])
        let part2 = Data(fullBytes[splitIndex...])

        listener.newConnectionHandler = { conn in
            conn.start(queue: serverQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                guard let data, let req = String(data: data, encoding: .utf8) else { return }
                if req.hasPrefix("GET / ") {
                    let html = "<!doctype html><html><body>nw-test</body></html>"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
                let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nX-Content-Type-Options: nosniff\r\nX-Test-Session: sid-123\r\nSet-Cookie: hidden=secret; Path=/\r\nTransfer-Encoding: chunked\r\n\r\n"
                conn.send(content: Data(headers.utf8), completion: .contentProcessed { _ in
                    serverQueue.asyncAfter(deadline: .now() + .milliseconds(450)) {
                        var c1 = Data(String(format: "%x\r\n", part1.count).utf8)
                        c1.append(part1)
                        c1.append(Data("\r\n".utf8))
                        conn.send(content: c1, completion: .contentProcessed { _ in
                            serverQueue.asyncAfter(deadline: .now() + .milliseconds(120)) {
                                var c2 = Data(String(format: "%x\r\n", part2.count).utf8)
                                c2.append(part2)
                                c2.append(Data("\r\n0\r\n\r\n".utf8))
                                conn.send(content: c2, completion: .contentProcessed { _ in conn.cancel() })
                            }
                        })
                    }
                })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        listener.stateUpdateHandler = nil
                        cont.resume(returning: p)
                    }
                case .failed(let err):
                    listener.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: serverQueue)
        }
        defer { listener.cancel() }

        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "NW", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }

        let bridge = try #require(tab.geminiWebChannelBridge)
        bridge.allowHTTPForTesting = true
        bridge.allowedHostsForTesting = ["127.0.0.1"]
        var bridgeEvents: [String] = []
        bridge.onDiagnosticEvent = { bridgeEvents.append($0) }

        let testToken = "testnwtoken"
        let ucc = tab.webView.configuration.userContentController
        ucc.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.clientRelayScriptSource(channelToken: testToken, allowAnyOriginForTesting: true),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
        ucc.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.pageWorldXHRShimSource(
                channelToken: testToken,
                targetHosts: ["127.0.0.1"],
                allowAnyOriginForTesting: true
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        ))

        var finished = false
        tab.onDidFinishLoad = { _, url in
            if url?.host == "127.0.0.1" { finished = true }
        }
        tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        for _ in 0..<150 where !finished { try await Task.sleep(for: .milliseconds(30)) }
        try #require(finished)

        let rawResult = try await tab.webView.callAsyncJavaScript("""
        return await new Promise((resolve, reject) => {
            const t0 = performance.now();
            let headersMs = -1;
            let progressCount = 0;
            const xhr = new XMLHttpRequest();
            xhr.open('GET', '/stream');
            xhr.setRequestHeader('X-Custom', 'val');
            xhr.onreadystatechange = () => {
                if (xhr.readyState === 2 && headersMs < 0) {
                    headersMs = Math.round(performance.now() - t0);
                }
            };
            xhr.onprogress = () => { progressCount++; };
            xhr.onload = () => {
                resolve({
                    headersMs,
                    totalMs: Math.round(performance.now() - t0),
                    status: xhr.status,
                    sessionHeader: xhr.getResponseHeader('X-Test-Session'),
                    cookieHeader: xhr.getResponseHeader('Set-Cookie'),
                    text: xhr.responseText,
                    progressCount,
                    webkitHidden: typeof window.webkit === 'undefined'
                });
            };
            xhr.onerror = () => reject(new Error('xhr error'));
            xhr.send();
        });
        """, arguments: [:], in: nil, contentWorld: .page)

        let dict = try #require(rawResult as? [String: Any])
        let headersMs = try #require(dict["headersMs"] as? Int)
        let totalMs = try #require(dict["totalMs"] as? Int)
        #expect(dict["status"] as? Int == 200)
        #expect(dict["sessionHeader"] as? String == "sid-123")
        #expect(dict["cookieHeader"] == nil || dict["cookieHeader"] is NSNull)
        #expect(dict["text"] as? String == fullMessage)
        #expect((dict["progressCount"] as? Int ?? 0) >= 2)
        #expect(dict["webkitHidden"] as? Bool == true)
        #expect(totalMs >= 450)
        #expect(bridgeEvents.contains { $0.hasPrefix("nwStreamStart ") })
        #expect(bridgeEvents.contains { $0.hasPrefix("nwStreamHeaders ") })
        #expect(bridgeEvents.contains { $0.hasPrefix("nwStreamEnd ") && $0.contains("ok=true") })
        // macOS 15.4+ の NWLoader (usesClassicLoadingMode = false) ではボディ到着(450ms)より前にヘッダが到達する (#110)
        if #available(macOS 15.4, *) {
            #expect(headersMs >= 0 && headersMs < 350)
        }
    }

    @Test("clientErrorObserverJS retries failed same-origin async /_next/static/ scripts preserving nonce under strict-dynamic CSP (#130)")
    func nextStaticImmutableScriptRetriesAfter503UnderStrictDynamicCSP() async throws {
        final class HitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var okChunkHits = 0
            var otherScriptHits = 0
            func recordOkChunk() -> Int {
                lock.lock(); defer { lock.unlock() }
                okChunkHits += 1
                return okChunkHits
            }
            func recordOtherScript() -> Int {
                lock.lock(); defer { lock.unlock() }
                otherScriptHits += 1
                return otherScriptHits
            }
        }
        let hits = HitCounter()
        let serverQueue = DispatchQueue(label: "arch.test.muse-script-retry")
        let listener = try NWListener(using: .tcp, on: .any)
        let html = """
        <!doctype html><html><head>
        <script src="/_next/static/immutable/chunks/muse-chunk.js" async nonce="testnonce123"></script>
        <script src="/other/regular-script.js" async nonce="testnonce123"></script>
        </head><body><img src="/slow-hold.png"></body></html>
        """
        listener.newConnectionHandler = { conn in
            conn.start(queue: serverQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let req = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let firstLine = req.split(separator: "\r\n").first.map(String.init) ?? ""
                if firstLine.contains("slow-hold.png") {
                    // Hold document in readyState === 'interactive' for 1.2s so MemoryCache failed-resource bug is tested!
                    serverQueue.asyncAfter(deadline: .now() + .milliseconds(1200)) {
                        let resp = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    }
                    return
                }
                let response: String
                if firstLine.contains("muse-chunk.js") {
                    let count = hits.recordOkChunk()
                    if count == 1 {
                        let body = "<html><body>timed out</body></html>"
                        response = "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html\r\nCache-Control: no-cache\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    } else {
                        let body = "window.__museChunkLoaded = document.currentScript && document.currentScript.getAttribute('src');"
                        response = "HTTP/1.1 200 OK\r\nContent-Type: application/javascript; charset=utf-8\r\nCache-Control: public,max-age=31536000,immutable\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    }
                } else if firstLine.contains("regular-script.js") {
                    _ = hits.recordOtherScript()
                    let body = "server error"
                    response = "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\nCache-Control: no-cache\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                } else {
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Security-Policy: script-src 'self' 'nonce-testnonce123' 'strict-dynamic'\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                }
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        listener.stateUpdateHandler = nil
                        cont.resume(returning: p)
                    }
                case .failed(let err):
                    listener.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: serverQueue)
        }
        defer { listener.cancel() }

        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "MuseRetry", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }

        var clientErrors: [String] = []
        tab.onClientError = { _, _, detail in clientErrors.append(detail) }

        tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        var loadedSrc: String?
        var loadedWhileInteractive = false
        for _ in 0..<80 {
            if let val = try? await tab.webView.evaluateJavaScript("window.__museChunkLoaded") as? String, !val.isEmpty {
                loadedSrc = val
                let rs = try? await tab.webView.evaluateJavaScript("document.readyState") as? String
                loadedWhileInteractive = (rs == "interactive")
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(300))

        #expect(loadedSrc == "/_next/static/immutable/chunks/muse-chunk.js")
        #expect(loadedWhileInteractive)
        #expect(hits.okChunkHits == 2)
        // Non-/_next/static/ scripts must never be retried
        #expect(hits.otherScriptHits == 1)
        #expect(!clientErrors.contains { $0.contains("csp") })
        #expect(clientErrors.contains { $0.contains("scriptRetry") && $0.contains("attempt=1 load") })
    }

    @Test("ManagedWebTab automatically retries main-frame GET HTTP 503 proxy timeout (x-fb-error-from: fwdproxy) without committing error text (#130)")
    func mainFrameProxy503AutoRetriesCleanly() async throws {
        final class HitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var mainHits = 0
            func record() -> Int {
                lock.lock(); defer { lock.unlock() }
                mainHits += 1
                return mainHits
            }
        }
        let hits = HitCounter()
        let serverQueue = DispatchQueue(label: "arch.test.muse-main-503")
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { conn in
            conn.start(queue: serverQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                let count = hits.record()
                let response: String
                if count == 1 {
                    let body = "AsyncSocketException: timed out to start connect, type = Timed out"
                    response = "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\nx-fb-error-from: fwdproxy\r\nproxy-status: destination_unavailable\r\nCache-Control: no-cache\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                } else {
                    let body = "<!doctype html><html><body><h1 id='ok'>Muse Ready</h1></body></html>"
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                }
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        listener.stateUpdateHandler = nil
                        cont.resume(returning: p)
                    }
                case .failed(let err):
                    listener.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: serverQueue)
        }
        defer { listener.cancel() }

        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "Muse503", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }

        var finished = false
        var failNotes: [String] = []
        tab.onDidFinishLoad = { _, url in
            if url?.host == "127.0.0.1" { finished = true }
        }
        tab.onDidFailLoadWithError = { _, _, msg in failNotes.append(msg) }

        tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        for _ in 0..<80 where !finished {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(finished)
        let text = try await tab.webView.evaluateJavaScript("document.body.innerText") as? String
        #expect(hits.mainHits == 2)
        #expect(text?.contains("Muse Ready") == true)
        #expect(text?.contains("AsyncSocketException") != true)
        #expect(tab.runtime.loadError == nil)
        #expect(failNotes.contains { $0.contains("autoRetry1 HTTP 503") })
    }

    @Test("scriptRetry recovers from 3 consecutive 503 failures (initial + 2 retry 503s) on attempt 3 (#150)")
    func scriptRetryRecoversOnThirdAttemptAfterConsecutive503s() async throws {
        final class HitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var chunkHits = 0
            func recordChunk() -> Int {
                lock.lock(); defer { lock.unlock() }
                chunkHits += 1
                return chunkHits
            }
        }
        let hits = HitCounter()
        let serverQueue = DispatchQueue(label: "arch.test.muse-chunk-3x503")
        let listener = try NWListener(using: .tcp, on: .any)
        let html = """
        <!doctype html><html><head>
        <script async nonce="testnonce456" src="/_next/static/immutable/chunks/flaky-chunk.js"></script>
        </head><body>ok</body></html>
        """
        listener.newConnectionHandler = { conn in
            conn.start(queue: serverQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = req.split(separator: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let response: String
                if path == "/_next/static/immutable/chunks/flaky-chunk.js" {
                    let count = hits.recordChunk()
                    // 1st (initial <script>), 2nd (attempt 1 fetch), 3rd (attempt 2 fetch) all return 503;
                    // 4th (attempt 3 fetch) succeeds with 200 OK.
                    if count <= 3 {
                        let body = "upstream timeout"
                        response = "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\nCache-Control: no-cache\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    } else {
                        let body = "window.__flakyChunkRecovered = 'attempt3';"
                        response = "HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nCache-Control: public, max-age=31536000, immutable\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    }
                } else {
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Security-Policy: script-src 'self' 'nonce-testnonce456' 'strict-dynamic'\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                }
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        listener.stateUpdateHandler = nil
                        cont.resume(returning: p)
                    }
                case .failed(let err):
                    listener.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: serverQueue)
        }
        defer { listener.cancel() }

        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "FlakyChunk", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }

        var clientErrors: [String] = []
        tab.onClientError = { _, _, detail in clientErrors.append(detail) }

        tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        var recovered: String?
        for _ in 0..<120 {
            if let val = try? await tab.webView.evaluateJavaScript("window.__flakyChunkRecovered") as? String, !val.isEmpty {
                recovered = val
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(recovered == "attempt3")
        #expect(hits.chunkHits == 4)
        #expect(clientErrors.contains { $0.contains("scriptRetry") && $0.contains("attempt=1 http=503") })
        #expect(clientErrors.contains { $0.contains("scriptRetry") && $0.contains("attempt=2 http=503") })
        #expect(clientErrors.contains { $0.contains("scriptRetry") && $0.contains("attempt=3 load") })
    }
}
