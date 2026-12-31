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
}
