import AppKit
import Foundation
import Testing
import WebKit
@testable import ArchCore

/// 実際の WebKit で、ライト配色が色だけを和らげ、ページの CSS の働きを壊さないことを確かめる。
@MainActor
@Suite("LightColor", .serialized)
struct LightColorTests {
    private func load(
        _ html: String,
        config: DarkModeSiteConfig = .init(activation: .light),
        appearance: NSAppearance.Name = .aqua
    ) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: DarkModeEngine.documentStartScript(settings: DarkModeSettings(global: config)),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        webView.appearance = NSAppearance(named: appearance)
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        try await wait(webView, until: "document.readyState === 'complete' && document.body !== null")
        return webView
    }

    private func wait(_ webView: WKWebView, until condition: String, _ location: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<60 {
            if (try? await webView.evaluateJavaScript(condition)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("条件を満たさなかった: \(condition)", sourceLocation: location)
    }

    private func expect(
        _ webView: WKWebView, _ selector: String, _ property: String, _ value: String,
        _ location: SourceLocation = #_sourceLocation
    ) async throws {
        let script = "getComputedStyle(document.querySelector('\(selector)')).getPropertyValue('\(property)')"
        var actual = ""
        for _ in 0..<60 {
            actual = (try? await webView.evaluateJavaScript(script)) as? String ?? ""
            if actual == value { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("\(selector) の \(property): \(actual)（期待: \(value)）", sourceLocation: location)
    }

    private let white = "rgb(220, 218, 215)"
    private let black = "rgb(24, 26, 27)"
    private let red = "rgb(227, 41, 36)"

    @Test func softensWhiteAndTextButKeepsVividColorsAndImages() async throws {
        let webView = try await load("""
        <style>body { background: #fff; color: #000 } .red { background: #e53935 } .clear { background: transparent }</style>
        <body><p class="red">a</p><p class="clear">b</p><img></body>
        """)
        try await expect(webView, "body", "background-color", white)
        try await expect(webView, "body", "color", black)
        try await expect(webView, ".red", "background-color", red)
        try await expect(webView, ".clear", "background-color", "rgba(0, 0, 0, 0)")
        try await expect(webView, "img", "filter", "none")
        try await expect(webView, "html", "filter", "none")
    }

    @Test func pageWithoutStylesIsSoftened() async throws {
        let webView = try await load("<body><p>text <a href='https://example.com/new'>link</a></p></body>")
        try await expect(webView, "html", "background-color", white)
        try await expect(webView, "p", "color", black)
        try await expect(webView, "a", "color", "rgb(0, 0, 230)")
    }

    @Test func oldStyleAttributesAreSoftenedBelowPageCSS() async throws {
        let webView = try await load("""
        <style>#b { background-color: #e53935 }</style>
        <body bgcolor="#ffffff" text="#000000"><table><tr><td id="a" bgcolor="ffffff">a</td><td id="b" bgcolor="#ffffff">b</td></tr></table>
        <font color="red">c</font></body>
        """)
        try await expect(webView, "body", "background-color", white)
        try await expect(webView, "body", "color", black)
        try await expect(webView, "#a", "background-color", white)
        try await expect(webView, "#b", "background-color", red)
    }

    @Test func cascadeIsPreserved() async throws {
        let webView = try await load("""
        <style>
        .a { background: #fff } .a { background: none } .b { color: #000 !important } p.b { color: #fff }
        .c { background: #fff; background-position: 1px 2px } .c { background-position: 10px 20px }
        @media (min-width: 1px) { .d { color: #000 } }
        @supports (color: red) { @layer x { .e { color: #000 } } }
        </style>
        <body><p class="a">a</p><p class="b">b</p><p class="c">c</p><p class="d">d</p><p class="e">e</p></body>
        """)
        try await expect(webView, ".a", "background-color", "rgba(0, 0, 0, 0)")
        try await expect(webView, ".b", "color", black)
        try await expect(webView, ".c", "background-position", "10px 20px")
        try await expect(webView, ".c", "background-color", white)
        try await expect(webView, ".d", "color", black)
        try await expect(webView, ".e", "color", black)
    }

    @Test func variablesAreSoftenedOnce() async throws {
        let webView = try await load("""
        <style>
        :root { --bg: #fff; --rgb: 255 255 255; --hsl: 0 0% 100%; --alias: var(--rgb); --size: 10 20 30; --font: Arial, Black }
        .a { background: var(--bg) } .b { background: rgb(var(--rgb)) } .c { background: hsl(var(--hsl)) }
        .d { background: rgb(var(--alias)) } .e { --o: 1; background: rgb(255 255 255 / var(--o)) }
        .f { background: var(--none, #fff) }
        </style>
        <body><p class="a">a</p><p class="b">b</p><p class="c">c</p><p class="d">d</p><p class="e">e</p><p class="f">f</p></body>
        """)
        for selector in [".a", ".b", ".c", ".d", ".e", ".f"] {
            try await expect(webView, selector, "background-color", white)
        }
        try await expect(webView, "html", "--size", "10 20 30")
        try await expect(webView, "html", "--font", "Arial, Black")
    }

    @Test func gradientsShadowsAndURLsKeepTheirShape() async throws {
        let webView = try await load("""
        <style>.a { background-image: url("https://example.com/white#fff.png"), linear-gradient(#fff, rgba(255, 255, 255, .5)) }</style>
        <body><p class="a">a</p></body>
        """)
        try await expect(webView, ".a", "background-image",
            "url(\"https://example.com/white#fff.png\"), linear-gradient(rgb(220, 218, 215), rgba(220, 218, 215, 0.5))")
    }

    @Test func inlineStylesAreSoftenedWithoutRewritingTheAttribute() async throws {
        let webView = try await load("""
        <body><div id="a" contenteditable style="background: #fff; color:#000">a</div><div id="b" style="width:1px;background-color:#fff">b</div>
        <div id="c" style="background-color:#ffffff00">c</div></body>
        """)
        try await expect(webView, "#a", "background-color", white)
        try await expect(webView, "#a", "color", black)
        try await expect(webView, "#b", "background-color", white)
        try await wait(webView, until: "document.querySelector('#a').getAttribute('style') === 'background: #fff; color:#000'")
        _ = try await webView.evaluateJavaScript("document.querySelector('#b').style.backgroundColor = '#e53935'; 0")
        try await expect(webView, "#b", "background-color", red)
    }

    @Test func stylesAddedLaterAreSoftened() async throws {
        let webView = try await load("<style id='s'>.a { color: #000 }</style><body><p class='a'>a</p><p class='b'>b</p></body>")
        try await expect(webView, ".a", "color", black)
        _ = try await webView.evaluateJavaScript("""
        document.querySelector('#s').sheet.insertRule('.b { background-color: #fff }', 0);
        document.head.insertAdjacentHTML('beforeend', '<style>.c { background-color: #fff }</style>');
        document.body.insertAdjacentHTML('beforeend', '<p class="c" id="c" style="color: #000">c</p>'); 0
        """)
        try await expect(webView, ".b", "background-color", white)
        try await expect(webView, ".c", "background-color", white)
        try await expect(webView, ".c", "color", black)
        try await expect(webView, ".a", "color", black)
    }

    @Test func shadowDOMAndConstructedSheetsAreSoftened() async throws {
        let webView = try await load("""
        <body><div id="h"></div><script>
        const root = document.querySelector('#h').attachShadow({ mode: 'open' });
        root.innerHTML = '<style>p { color: #000 }</style><p>a</p>';
        const sheet = new CSSStyleSheet(); sheet.replaceSync('p { background-color: #fff }');
        root.adoptedStyleSheets = [sheet];
        </script></body>
        """)
        let style = "getComputedStyle(document.querySelector('#h').shadowRoot.querySelector('p'))"
        try await wait(webView, until: "\(style).color === '\(black)' && \(style).backgroundColor === '\(white)'")
    }

    @Test func adjustmentsAndTurningOffUseOriginalColors() async throws {
        let html = "<style>:root { --x: #fff } body { background: var(--x); color: #000 }</style><body style='border: 1px solid #fff'>a</body>"
        let webView = try await load(html)
        try await expect(webView, "body", "background-color", white)
        func apply(_ config: DarkModeSiteConfig) async throws {
            _ = try await webView.evaluateJavaScript(DarkModeEngine.liveUpdateScript(for: config) + ";0", in: nil, contentWorld: .defaultClient)
        }
        try await apply(.init(activation: .light, brightness: 50))
        try await expect(webView, "body", "background-color", "rgb(110, 109, 108)")
        try await apply(.init(activation: .light))
        try await expect(webView, "body", "background-color", white)
        try await apply(.init(activation: .off))
        try await expect(webView, "body", "background-color", "rgb(255, 255, 255)")
        try await expect(webView, "body", "color", "rgb(0, 0, 0)")
        try await expect(webView, "body", "border-top-color", "rgb(255, 255, 255)")
        try await wait(webView, until: "!document.querySelector('[data-arch-light]')")
    }

    @Test func darkPageAndPrintKeepOriginalColors() async throws {
        let dark = try await load("<style>body { background: #111; color: #eee }</style><body>a</body>")
        try await expect(dark, "body", "background-color", "rgb(17, 17, 17)")
        let schemeOnly = try await load("<style>:root { color-scheme: dark }</style><body>a</body>")
        try await expect(schemeOnly, "html", "background-color", "rgba(0, 0, 0, 0)")
        let page = try await load("<style>body { background: #fff }</style><body>a</body>")
        try await expect(page, "body", "background-color", white)
        page.mediaType = "print"
        try await expect(page, "body", "background-color", "rgb(255, 255, 255)")
        page.mediaType = "screen"
        try await expect(page, "body", "background-color", white)
    }

    @Test func autoHandsOverToDarkColorsAndBack() async throws {
        let webView = try await load("<style>body { background: #fff } p { color: #000 }</style><body><p>a</p></body>", config: .init(activation: .auto))
        try await expect(webView, "body", "background-color", white)
        webView.appearance = NSAppearance(named: .darkAqua)
        try await expect(webView, "p", "color", "rgb(0, 0, 0)")
        try await wait(webView, until: "getComputedStyle(document.documentElement).filter.includes('invert')")
        webView.appearance = NSAppearance(named: .aqua)
        try await expect(webView, "p", "color", black)
        try await expect(webView, "html", "filter", "none")
    }

    @Test func stylesheetRequestsFollowPageSecurity() throws {
        func allowed(_ url: String, _ page: String) -> Bool {
            StylesheetLoader.isAllowed(URL(string: url)!, from: URL(string: page)!)
        }
        #expect(allowed("https://cdn.example/a.css", "https://example.com/"))
        #expect(allowed("http://cdn.example/a.css", "http://example.com/"))
        #expect(!allowed("http://cdn.example/a.css", "https://example.com/"))
        #expect(!allowed("file:///etc/passwd", "https://example.com/"))
        func decode(_ type: String, status: Int = 200) -> String? {
            let response = HTTPURLResponse(url: URL(string: "https://a.example/")!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
            return StylesheetLoader.decode(Data("a{}".utf8), response: response)
        }
        #expect(decode("text/css; charset=utf-8") == "a{}")
        #expect(decode("text/html") == nil && decode("text/css", status: 404) == nil)
    }

    @Test func defaultColorsNeverBeatLayeredPageStyles() async throws {
        let webView = try await load("""
        <style>@layer base { a { color: inherit } td { background-color: #e53935 } .button { background: #000; color: #fff } }</style>
        <body><a id="plain" href="https://example.com/x">a</a><a class="button" href="https://example.com/y">b</a>
        <table><tr><td bgcolor="#ffffff">c</td></tr></table></body>
        """)
        try await expect(webView, "#plain", "color", black)
        try await expect(webView, ".button", "color", white)
        try await expect(webView, "td", "background-color", red)
    }

    @Test func largeThemeIsSoftenedAndRestoredExactly() async throws {
        let variables = (0..<60).map { "--c\($0): #ffffff" }.joined(separator: "; ")
        let webView = try await load("""
        <style>:root { \(variables); --part: 255, 255, 255; --text: "a;b(#fff"; color-scheme: light; background: var(--none, #fff) }
        .a { background: var(--c59) } .b { background: rgba(var(--part), 1) }</style><body><p class="a">a</p><p class="b">b</p></body>
        """)
        try await expect(webView, ".a", "background-color", white)
        try await expect(webView, ".b", "background-color", white)
        try await expect(webView, "html", "background-color", white)
        try await expect(webView, "html", "--text", "\"a;b(#fff\"")
        _ = try await webView.evaluateJavaScript(
            DarkModeEngine.liveUpdateScript(for: .init(activation: .off)) + ";0", in: nil, contentWorld: .defaultClient)
        try await expect(webView, "html", "--c59", "#ffffff")
        try await expect(webView, "html", "--part", "255, 255, 255")
        try await expect(webView, "html", "background-color", "rgb(255, 255, 255)")
    }

    @Test func remainingWhiteSurfacesAreSoftenedButSmallPartsAndVideosAreNot() async throws {
        let webView = try await load("""
        <style>#styled { background: #e53935 }</style>
        <body><input id="text"><textarea id="area"></textarea><input id="check" type="checkbox"><input id="styled">
        <div id="big" style="width: 200px; height: 60px">a</div><div id="small" style="width: 12px; height: 12px"></div>
        <iframe id="page" srcdoc="a"></iframe><iframe id="video" allowfullscreen srcdoc="a"></iframe><img id="image"></body>
        """)
        try await expect(webView, "#text", "background-color", white)
        try await expect(webView, "#area", "background-color", white)
        try await expect(webView, "#styled", "background-color", red)
        try await expect(webView, "#page", "filter", "brightness(0.856)")
        try await expect(webView, "#video", "filter", "none")
        try await expect(webView, "#image", "filter", "none")
        // CSS からは見つけられない白（アニメーションで付いた色）を再現する。
        _ = try await webView.evaluateJavaScript("""
        for (const id of ['big', 'small']) {
            const node = document.getElementById(id); node.remove();
            node.animate([{ backgroundColor: '#fff' }, { backgroundColor: '#fff' }], { duration: 1, fill: 'forwards' });
            document.body.append(node);
        } 0
        """)
        try await expect(webView, "#big", "background-color", white)
        try await wait(webView, until: "!document.querySelector('#small').hasAttribute('data-arch-light-white') && !document.querySelector('#check').hasAttribute('data-arch-light-white')")
        _ = try await webView.evaluateJavaScript(
            DarkModeEngine.liveUpdateScript(for: .init(activation: .off)) + ";0", in: nil, contentWorld: .defaultClient)
        try await wait(webView, until: "!document.querySelector('[data-arch-light-white]') && getComputedStyle(document.querySelector('#page')).filter === 'none'")
    }
}
