import AppKit
import Testing
import WebKit
@testable import ArchCore

/// 実際の WebKit で、反転前の配色と「元から暗いページ」の扱いを確かめる (#175)。
@MainActor
@Suite("DarkModeRendering", .serialized)
struct DarkModeRenderingTests {
    private func computed(_ html: String, config: DarkModeSiteConfig = .init(activation: .on)) async throws -> [String: String] {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: DarkModeEngine.documentStartScript(settings: DarkModeSettings(global: config)),
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        webView.appearance = NSAppearance(named: .darkAqua)
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        let script = """
        (document.readyState === 'complete' && document.getElementById('probe')) ? {
            filter: getComputedStyle(document.documentElement).filter,
            text: getComputedStyle(document.getElementById('probe')).color,
            field: getComputedStyle(document.querySelector('input')).backgroundColor
        } : null
        """
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(50))
            if let value = try? await webView.evaluateJavaScript(script) as? [String: String] { return value }
        }
        throw CancellationError()
    }

    private let content = "<p id=\"probe\">text</p><input>"

    @Test func lightPageKeepsDarkTextAndLightFieldsBeforeInversion() async throws {
        let value = try await computed("<html><body>\(content)</body></html>")
        #expect(value["filter"]?.contains("invert") == true)
        #expect(value["text"] == "rgb(0, 0, 0)")
        #expect(value["field"] == "rgb(255, 255, 255)")
    }

    @Test(arguments: [
        "<style>body { background: #111; color: #eee }</style>",
        "<style>html { background: #202124; color: #e8eaed }</style>",
        "<meta name=\"color-scheme\" content=\"light dark\">",
    ])
    func darkPageIsNotInverted(head: String) async throws {
        let value = try await computed("<html><head>\(head)</head><body>\(content)</body></html>")
        #expect(value["filter"] == "none")
    }

    // MARK: - 判定し直しと画像の補正

    private static let redImage = "data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22100%22 height=%22100%22%3E%3Crect width=%22100%22 height=%22100%22 fill=%22red%22/%3E%3C/svg%3E"

    private func load(
        _ html: String,
        config: DarkModeSiteConfig = .init(activation: .on),
        appearance: NSAppearance.Name = .darkAqua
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

    private func wait(_ webView: WKWebView, until condition: String) async throws {
        for _ in 0..<100 {
            if (try? await webView.evaluateJavaScript(condition)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("条件を満たさなかった: \(condition)")
    }

    private let isInverted = "getComputedStyle(document.documentElement).filter.includes('invert')"

    @Test(arguments: ["oklch(1 0 0)", "lab(98 0 0)", "color(srgb 1 1 1)", "color-mix(in oklab, white 90%, black)"])
    func lightPageInModernColorSpaceIsInverted(color: String) async throws {
        let webView = try await load("<body style=\"background: \(color)\"><p>text</p></body>")
        try await wait(webView, until: isInverted)
    }

    @Test func darkPageInModernColorSpaceIsNotInverted() async throws {
        let webView = try await load("<body style=\"background: oklch(0.15 0 0)\"><p>text</p></body>")
        try await wait(webView, until: "!\(isInverted)")
    }

    @Test func nativeDarkPageIsJudgedAgainWhenSystemAppearanceChanges() async throws {
        let html = "<style>@media (prefers-color-scheme: dark) { body { background: #111; color: #eee } }</style><body>text</body>"
        let webView = try await load(html, config: .init(activation: .auto), appearance: .aqua)
        webView.appearance = NSAppearance(named: .darkAqua)
        try await wait(webView, until: "matchMedia('(prefers-color-scheme: dark)').matches && !\(isInverted)")
    }

    @Test func pageThemeToggleIsJudgedAgainEvenWithTransition() async throws {
        let html = "<style>body { background: #fff; transition: all .3s } body.dark { background: #111; color: #eee }</style><body>text</body>"
        let webView = try await load(html)
        try await wait(webView, until: isInverted)
        _ = try await webView.evaluateJavaScript("document.body.className = 'dark'; 0")
        try await wait(webView, until: "!\(isInverted)")
        _ = try await webView.evaluateJavaScript("document.body.className = ''; 0")
        try await wait(webView, until: isInverted)
    }

    @Test(arguments: [DarkModeStrategy.dynamic, .filter])
    func pictureIsCorrectedExactlyOnce(strategy: DarkModeStrategy) async throws {
        let webView = try await load(
            "<body><picture><img src='\(Self.redImage)'></picture></body>",
            config: .init(activation: .on, strategy: strategy))
        try await wait(webView, until: """
        getComputedStyle(document.querySelector('picture')).filter === 'none'
            && getComputedStyle(document.querySelector('img')).filter.includes('invert')
        """)
    }

    @Test func backgroundImagesAreCorrectedWithoutTouchingIconsOrPageBackdrops() async throws {
        let html = """
        <style>
        .photo { width: 100px; height: 100px; background: url("\(Self.redImage)") }
        .icon { width: 20px; height: 20px; background: url("\(Self.redImage)") }
        .backdrop { min-height: 900px; background: url("\(Self.redImage)") }
        </style>
        <body><div class="backdrop">text<div id="photo" class="photo"></div><div id="icon" class="icon"></div></div></body>
        """
        let webView = try await load(html)
        let corrected = { (selector: String) in "getComputedStyle(document.querySelector('\(selector)')).filter.includes('invert')" }
        try await wait(webView, until: corrected("#photo"))
        try await wait(webView, until: "!\(corrected("#icon")) && !\(corrected(".backdrop"))")
        // 後から追加された要素にも効く。
        _ = try await webView.evaluateJavaScript("""
        document.body.insertAdjacentHTML('beforeend', '<div id="late" class="photo"></div>'); 0
        """)
        try await wait(webView, until: corrected("#late"))
        // オフにすると目印ごと片付く。
        _ = try await webView.evaluateJavaScript(
            DarkModeEngine.liveUpdateScript(for: .init(activation: .off)) + ";0", in: nil, contentWorld: .defaultClient)
        try await wait(webView, until: "!\(isInverted) && !document.querySelector('[\(DarkModeEngine.backgroundMarker)]')")
    }

    @Test func printedPageKeepsOriginalColors() async throws {
        let webView = try await load("<body>text</body>")
        try await wait(webView, until: isInverted)
        webView.mediaType = "print"
        try await wait(webView, until: "matchMedia('print').matches && !\(isInverted)")
    }

    private let isSoftened = "/^brightness/.test(getComputedStyle(document.documentElement).filter)"

    @Test func lightColorsSoftenBrightPageAndLeaveDarkPageAlone() async throws {
        let bright = try await load("<body>text</body>", config: .init(activation: .light, strategy: .filter))
        try await wait(bright, until: isSoftened)
        let dark = try await load("<body style=\"background: #111; color: #eee\">text</body>", config: .init(activation: .light))
        try await wait(dark, until: "getComputedStyle(document.documentElement).filter === 'none'")
    }

    @Test func autoSwitchesBetweenLightAndDarkColors() async throws {
        let webView = try await load("<body>text</body>", config: .init(activation: .auto, strategy: .filter), appearance: .aqua)
        try await wait(webView, until: isSoftened)
        webView.appearance = NSAppearance(named: .darkAqua)
        try await wait(webView, until: isInverted)
        webView.appearance = NSAppearance(named: .aqua)
        try await wait(webView, until: isSoftened)
    }
}
