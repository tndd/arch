import Foundation
@preconcurrency import WebKit

/// 配色のスクリプトが動いている埋め込みページ（iframe）を覚える。
/// 設定の変更を読み込み済みの埋め込みにも届けるために使う。呼び出せるのは `.defaultClient` のスクリプトだけ。
@MainActor
final class PageColorFrames: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = PageColorFrames()
    nonisolated static let handlerName = "archColorFrame"

    private final class Frames {
        var active: [String: WKFrameInfo] = [:]
        var latest: String?
    }
    private let frames = NSMapTable<WKWebView, Frames>.weakToStrongObjects()

    private func state(for webView: WKWebView) -> Frames {
        if let known = frames.object(forKey: webView) { return known }
        let known = Frames()
        frames.setObject(known, forKey: webView)
        return known
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let webView = message.webView else { return (nil, nil) }
        if message.frameInfo.isMainFrame {
            frames.removeObject(forKey: webView)
            return (nil, nil)
        }
        guard let id = message.body as? String else { return (nil, nil) }
        let known = state(for: webView)
        if id.hasPrefix("-") {
            known.active.removeValue(forKey: String(id.dropFirst()))
            return (nil, nil)
        }
        // 同じ文書が履歴から復元されても登録は一つ。表示を待つ間に変わった設定も返す。
        known.active[id] = message.frameInfo
        return (known.latest, nil)
    }

    func apply(_ config: DarkModeSiteConfig, in webView: WKWebView) {
        let known = state(for: webView)
        // 埋め込みには追加 CSS とフィルターを適用しない。変換器本体も再送しない。
        var embedded = config
        embedded.customCSS = ""
        let payload = DarkModeEngine.payloadJSON(for: embedded)
        known.latest = payload
        guard !known.active.isEmpty else { return }
        let script = "window.__archApplyFrame?.(\(payload))"
        for (id, frame) in known.active {
            webView.evaluateJavaScript(script, in: frame, in: .defaultClient) { [weak known] result in
                // プロセス終了などで pagehide が届かなかった場合も掃除する。
                if case .failure(let error as WKError) = result, error.code == .javaScriptInvalidFrameTarget,
                   known?.active[id] === frame {
                    known?.active.removeValue(forKey: id)
                }
            }
        }
    }
}
