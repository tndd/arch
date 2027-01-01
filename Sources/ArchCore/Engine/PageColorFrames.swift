import Foundation
@preconcurrency import WebKit

/// 配色のスクリプトが動いている埋め込みページ（iframe）を覚える。
/// 設定の変更を読み込み済みの埋め込みにも届けるために使う。呼び出せるのは `.defaultClient` のスクリプトだけ。
@MainActor
final class PageColorFrames: NSObject, WKScriptMessageHandler {
    static let shared = PageColorFrames()
    nonisolated static let handlerName = "archColorFrame"
    /// 広告の入れ替えで増え続けるページがあるため、古いものから忘れる。
    private static let maximumCount = 100

    private final class Frames { var list: [WKFrameInfo] = [] }
    private let frames = NSMapTable<WKWebView, Frames>.weakToStrongObjects()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView else { return }
        // ページ本体の読み込みが始まったら、前のページの分は捨てる。
        if message.frameInfo.isMainFrame { frames.removeObject(forKey: webView); return }
        let known = frames.object(forKey: webView) ?? Frames()
        known.list.append(message.frameInfo)
        if known.list.count > Self.maximumCount { known.list.removeFirst() }
        frames.setObject(known, forKey: webView)
    }

    /// すでに消えた埋め込みでは何も起きない。
    func evaluate(_ script: String, in webView: WKWebView) {
        for frame in frames.object(forKey: webView)?.list ?? [] {
            webView.evaluateJavaScript(script, in: frame, in: .defaultClient, completionHandler: nil)
        }
    }
}
