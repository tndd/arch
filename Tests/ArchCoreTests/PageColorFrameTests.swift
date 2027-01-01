import AppKit
import Network
import Testing
import WebKit
@testable import ArchCore

/// 埋め込みページ（iframe）の配色を、読み込みの途中の見え方も含めて確かめる。
/// 127.0.0.1 と localhost は別の配信元になるため、別ドメインの CSS も 1 つのサーバーで再現できる。
@MainActor
@Suite("PageColorFrame", .serialized)
struct PageColorFrameTests: PageColorTesting {
    static let defaultConfig = DarkModeSiteConfig(activation: .on)
    private let paper = "rgb(24, 26, 27)"

    /// 応答を遅らせられる最小の HTTP サーバー。
    private final class Server: @unchecked Sendable {
        struct Page: Sendable { var body: String, type = "text/html", delay = 0.0 }
        private let listener: NWListener
        private let pages: [String: Page]
        private let queue = DispatchQueue(label: "PageColorFrameTests")
        private var requests: [String] = []
        var port: UInt16 { listener.port?.rawValue ?? 0 }
        func count(_ path: String) -> Int { queue.sync { requests.filter { $0 == path }.count } }

        init(_ make: @Sendable (UInt16) -> [String: Page]) async throws {
            let port = UInt16.random(in: 20000...45000)
            listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            pages = make(port)
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
            for _ in 0..<40 {
                if case .ready = listener.state { return }
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        private func serve(_ connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                guard let self, let data else { connection.cancel(); return }
                let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                requests.append(path)
                let page = pages[path]
                let body = Data((page?.body ?? "").utf8)
                let head = "HTTP/1.1 \(page == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(page?.type ?? "text/plain")\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                queue.asyncAfter(deadline: .now() + (page?.delay ?? 0)) {
                    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        deinit { listener.cancel() }
    }

    /// 変換用の CSS を、決めた時間だけ遅らせて返す。
    private final class SlowStylesheet: NSObject, WKScriptMessageHandlerWithReply {
        var requested: [String] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            requested.append(message.body as? String ?? "")
            try? await Task.sleep(for: .milliseconds(900))
            return ("body { background: #fff; color: #000 }", nil)
        }
    }

    private func makeWebView(stylesheets: SlowStylesheet? = nil) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(
            source: DarkModeEngine.documentStartScript(settings: DarkModeSettings(global: Self.defaultConfig)),
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        controller.addScriptMessageHandler(PageColorFrames.shared, contentWorld: .defaultClient, name: PageColorFrames.handlerName)
        if let stylesheets {
            controller.addScriptMessageHandler(stylesheets, contentWorld: .defaultClient, name: PageColorScript.stylesheetHandlerName)
        }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        webView.appearance = NSAppearance(named: .aqua)
        return webView
    }

    /// 画面に出た色の明るさ（0...1）。読み込みの途中でも使える。
    private func brightness(_ webView: WKWebView, x: Double, y: Double) async throws -> Double {
        let image = try await webView.takeSnapshot(configuration: nil)
        let bitmap = NSBitmapImageRep(cgImage: try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        let scale = Double(bitmap.pixelsWide) / 400
        let color = try #require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }

    /// 決めた時間のあいだ撮り続けて、いちばん明るかった瞬間を返す。
    private func brightest(_ webView: WKWebView, x: Double, y: Double, seconds: Double) async throws -> Double {
        let end = ContinuousClock.now + .seconds(seconds)
        var result = 0.0
        while ContinuousClock.now < end {
            result = max(result, try await brightness(webView, x: x, y: y))
            try await Task.sleep(for: .milliseconds(50))
        }
        return result
    }

    private func frameColor(_ webView: WKWebView, _ selector: String = "body") async throws -> String {
        try await webView.evaluateJavaScript(
            "(() => { const page = document.querySelector('iframe').contentDocument; return page.defaultView.getComputedStyle(page.querySelector('\(selector)')).backgroundColor })()"
        ) as? String ?? ""
    }

    @Test func frameDoesNotFlashWhileItsPageIsOnTheWay() async throws {
        let server = try await Server { _ in [
            "/page": .init(body: "<body style='margin: 0; background: #fff'><iframe src='/slow' style='border: 0; width: 300px; height: 200px'></iframe>"),
            "/slow": .init(body: "<body style='background: #fff'><p>a</p>", delay: 0.8),
        ] }
        let webView = makeWebView()
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/page")!))
        try await wait(webView, until: "!!document.querySelector('iframe')")
        #expect(try await brightest(webView, x: 150, y: 150, seconds: 1.6) < 0.3)
        #expect(try await frameColor(webView) == paper)
    }

    @Test func frameDoesNotFlashWhileItsStylesheetIsFetched() async throws {
        let server = try await Server { port in [
            "/page": .init(body: "<body style='margin: 0; background: #fff'><iframe src='/frame' style='border: 0; width: 300px; height: 200px'></iframe>"),
            "/frame": .init(body: "<head><link rel='stylesheet' href='http://localhost:\(port)/a.css'></head><body><p>a</p>"),
            "/a.css": .init(body: "body { background: #fff; color: #000 }", type: "text/css"),
        ] }
        let stylesheets = SlowStylesheet()
        let webView = makeWebView(stylesheets: stylesheets)
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/page")!))
        try await wait(webView, until: "!!document.querySelector('iframe')")
        #expect(try await brightest(webView, x: 150, y: 150, seconds: 1.8) < 0.3)
        #expect(stylesheets.requested.count == 1)
        #expect(try await frameColor(webView) == paper)
    }

    /// 透明な埋め込みは、元から暗いページでも、変換したページでも下が透けて見える。
    @Test func clearFramesStayClear() async throws {
        let frame = { (style: String) in "<iframe style='border: 0; width: 200px; height: 200px' srcdoc=\"<body style='\(style)'><p>a</p>\"></iframe>" }
        let dark = try await load("<body style='margin: 0; background: #500; color: #fff'>\(frame("color: #fff"))\(frame(""))</body>")
        try await Task.sleep(for: .milliseconds(400))
        let red = try await brightness(dark, x: 200, y: 280)
        #expect(abs(try await brightness(dark, x: 100, y: 150) - red) < 0.02)
        #expect(abs(try await brightness(dark, x: 300, y: 150) - red) < 0.02)

        let light = try await load("<body style='margin: 0; background: #fff'>\(frame("color: #fff"))\(frame(""))</body>")
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await brightness(light, x: 100, y: 150) < 0.2)
        #expect(try await brightness(light, x: 300, y: 150) < 0.2)
    }

    @Test func hiddenAdsDoNotDisplaceVisibleFrame() async throws {
        let webView = try await load("<body><iframe srcdoc=\"<body style='background:white'>a\"></iframe>")
        let color = "getComputedStyle(document.querySelector('iframe').contentDocument.body).backgroundColor"
        try await wait(webView, until: "\(color) === '\(paper)'")
        _ = try await webView.evaluateJavaScript("""
        window.loadedAds = 0;
        document.body.insertAdjacentHTML('beforeend', '<iframe width=1 height=1 onload="loadedAds++" srcdoc=x></iframe>'.repeat(101)); 0
        """)
        try await wait(webView, until: "loadedAds === 101")
        try await apply(.init(activation: .off), to: webView)
        try await wait(webView, until: "\(color) === 'rgb(255, 255, 255)'")
    }

    @Test func newFrameUsesLiveSettings() async throws {
        let webView = try await load("<body>main</body>")
        try await apply(.init(activation: .off), to: webView)
        _ = try await webView.evaluateJavaScript("""
        document.body.innerHTML = '<iframe srcdoc="<body style=background:white>a"></iframe>'; 0
        """)
        try await wait(webView, until: "document.querySelector('iframe').contentDocument.body?.textContent === 'a'")
        let color = "getComputedStyle(document.querySelector('iframe').contentDocument.body).backgroundColor"
        try await wait(webView, until: "\(color) === 'rgb(255, 255, 255)'")
        try await apply(Self.defaultConfig, to: webView)
        try await wait(webView, until: "\(color) === '\(paper)'")
    }

    @Test func hiddenFrameUsesTheLatestSetting() async throws {
        let webView = try await load("<body><iframe width='1' height='1' srcdoc=\"<body style='background: #fff'>a\"></iframe></body>")
        try await apply(.init(activation: .off), to: webView)
        _ = try await webView.evaluateJavaScript("const f = document.querySelector('iframe'); f.width = 300; f.height = 200; 0")
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await frameColor(webView) == "rgb(255, 255, 255)")
        // 見えた後の変更は、これまでどおりすぐ反映する。
        try await apply(Self.defaultConfig, to: webView)
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await frameColor(webView) == paper)
    }

    @Test func frameFollowsSettingsAfterGoingBack() async throws {
        let server = try await Server { _ in [
            "/page": .init(body: "<body style='background: #fff'><iframe src='/frame' width='300' height='150'></iframe>"),
            "/frame": .init(body: "<body style='background: #fff'><p>a</p>"),
            "/next": .init(body: "<body id='next'><p>b</p>"),
        ] }
        let webView = makeWebView()
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/page")!))
        try await wait(webView, until: "document.readyState === 'complete' && !!document.querySelector('iframe')")
        _ = try await webView.evaluateJavaScript("window.isKept = true; 0")
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/next")!))
        try await wait(webView, until: "document.readyState === 'complete' && !!document.querySelector('#next')")
        webView.goBack()
        try await wait(webView, until: "window.isKept === true")
        try await Task.sleep(for: .milliseconds(200))
        try await apply(.init(activation: .off), to: webView)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await frameColor(webView) == "rgb(255, 255, 255)")
    }

    /// 目印の属性が、編集中の文書と一緒に保存されないようにする。
    @Test func editedDocumentGetsNoMarks() async throws {
        let icon = "data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%2232%22 height=%2232%22%3E%3Ccircle cx=%2216%22 cy=%2216%22 r=%2210%22/%3E%3C/svg%3E"
        let content = """
        <p>a</p><img width="32" height="32" src="\(icon)"><input value="b">
        <svg width="60" height="40"><rect fill="#ffffff" width="60" height="40"></rect><rect fill="#000000" width="9" height="9"></rect></svg>
        """
        let webView = try await load("<body><img id='outside' width='32' height='32' src=\"\(icon)\"><div id='edited' contenteditable>\(content)</div></body>")
        try await wait(webView, until: "document.querySelector('#outside').hasAttribute('data-arch-color-icon')")
        #expect(try await webView.evaluateJavaScript("document.querySelector('#edited').innerHTML.includes('data-arch')") as? Bool == false)
    }

    /// アプリからの通信には広告ブロックが効かない。WebKit が読めなかった CSS を代わりに取りに行かない。
    @Test func blockedStylesheetIsNotFetched() async throws {
        let server = try await Server { port in [
            "/page": .init(body: "<head><link rel='stylesheet' href='http://localhost:\(port)/blocked.css'></head><body><p>a</p>"),
            "/blocked.css": .init(body: "p { color: #000 }", type: "text/css"),
        ] }
        let store = try #require(WKContentRuleListStore.default())
        let name = "PageColorFrameTests"
        let rules = try #require(try await store.compileContentRuleList(
            forIdentifier: name, encodedContentRuleList: #"[{"trigger":{"url-filter":"blocked"},"action":{"type":"block"}}]"#))
        let stylesheets = SlowStylesheet()
        let webView = makeWebView(stylesheets: stylesheets)
        webView.configuration.userContentController.add(rules)
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/page")!))
        try await wait(webView, until: "document.readyState === 'complete' && !!document.querySelector('p')")
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.count("/blocked.css") == 0)
        #expect(stylesheets.requested.isEmpty)
        try await store.removeContentRuleList(forIdentifier: name)
    }
}
