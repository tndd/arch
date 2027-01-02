import AppKit
@preconcurrency import WebKit

/// 戻り先の画像がないとき（再起動やタブの復帰で履歴だけ戻した後など）に、画面の裏で読み込んで撮る。
/// 表示中のページの下に置き、撮り終えたら捨てる。
@MainActor
final class BackPagePreloader: NSObject, WKNavigationDelegate {
    private var shadow: WKWebView?
    private var loadingItem: ObjectIdentifier?
    private var onImage: ((CGImage) -> Void)?
    private var timeout: Task<Void, Never>?

    func preload(_ item: WKBackForwardListItem, behind webView: WKWebView, onImage: @escaping (CGImage) -> Void) {
        let id = ObjectIdentifier(item)
        guard id != loadingItem, ["http", "https", "file"].contains(item.url.scheme?.lowercased()),
              let host = webView.superview, !webView.bounds.isEmpty else { return }
        cancel()

        // ログイン状態と広告ブロック、配色の調整は表示中のページと揃える。受け口は持たせない。
        let source = webView.configuration
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = source.websiteDataStore
        configuration.applicationNameForUserAgent = source.applicationNameForUserAgent
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        for script in source.userContentController.userScripts {
            configuration.userContentController.addUserScript(script)
        }
        let shadow = WKWebView(frame: webView.frame, configuration: configuration)
        shadow.navigationDelegate = self
        host.addSubview(shadow, positioned: .below, relativeTo: webView)
        self.shadow = shadow
        loadingItem = id
        self.onImage = onImage

        if item.url.isFileURL {
            shadow.loadFileURL(item.url, allowingReadAccessTo: item.url.deletingLastPathComponent())
        } else {
            // 履歴の移動と同じく、手元にあれば通信せずに使う。
            shadow.load(URLRequest(url: item.url, cachePolicy: .returnCacheDataElseLoad))
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === shadow else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, 1200)))
        Task { [weak self] in
            // 読み込み直後の描き足しを少し待つ。
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, webView === self.shadow else { return }
            let image = try? await webView.takeSnapshot(configuration: configuration)
            var rect = CGRect(origin: .zero, size: image?.size ?? .zero)
            guard webView === self.shadow else { return }
            if let cgImage = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                self.onImage?(cgImage)
            }
            self.cancel()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === shadow { cancel() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === shadow { cancel() }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        shadow?.stopLoading()
        shadow?.removeFromSuperview()
        shadow = nil
        loadingItem = nil
        onImage = nil
    }
}
