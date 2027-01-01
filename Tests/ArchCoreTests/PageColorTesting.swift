import AppKit
import Testing
import WebKit
@testable import ArchCore

/// 色の変換を実際の WebKit で確かめるテストの共通処理。
@MainActor
protocol PageColorTesting {
    static var defaultConfig: DarkModeSiteConfig { get }
}

extension PageColorTesting {
    func load(_ html: String) async throws -> WKWebView { try await load(html, config: Self.defaultConfig) }

    /// 描画の直前に動く処理（requestAnimationFrame）は、画面に出ているときだけ動く。
    func load(_ html: String, inWindow: Bool) async throws -> WKWebView {
        try await load(html, config: Self.defaultConfig, inWindow: inWindow)
    }

    func load(
        _ html: String,
        config: DarkModeSiteConfig,
        appearance: NSAppearance.Name = .aqua,
        inWindow: Bool = false,
        beforeConversion: String = ""
    ) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: beforeConversion + "\n" + DarkModeEngine.documentStartScript(settings: DarkModeSettings(global: config)),
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        configuration.userContentController.addScriptMessageHandler(PageColorFrames.shared, contentWorld: .defaultClient, name: PageColorFrames.handlerName)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        webView.appearance = NSAppearance(named: appearance)
        if inWindow {
            let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = webView
            window.orderFrontRegardless()
        }
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        try await wait(webView, until: "location.href !== 'about:blank' && document.readyState === 'complete' && document.body !== null")
        return webView
    }

    func wait(_ webView: WKWebView, until condition: String, _ location: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<60 {
            if (try? await webView.evaluateJavaScript(condition)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("条件を満たさなかった: \(condition)", sourceLocation: location)
    }

    func expect(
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

    func apply(_ config: DarkModeSiteConfig, to webView: WKWebView) async throws {
        PageColorFrames.shared.apply(config, in: webView)
        _ = try await webView.evaluateJavaScript(DarkModeEngine.liveUpdateScript(for: config) + ";0", in: nil, contentWorld: .defaultClient)
    }
}
