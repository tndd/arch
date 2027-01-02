import AppKit
import Foundation
@preconcurrency import WebKit

/// Renders SVG favicon data cleanly at Retina resolution (128x128) using a lazily created offscreen WKWebView
/// that tears itself down after 5 seconds of inactivity so it never permanently keeps an extra WebContent process alive.
@MainActor
internal final class OffscreenSVGRenderer: NSObject, WKNavigationDelegate {
    static let shared = OffscreenSVGRenderer()

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Never>?
    private var loadTimeoutTask: Task<Void, Never>?
    private var isBusy = false
    private var waitQueue: [CheckedContinuation<Void, Never>] = []
    private var idleTeardownTask: Task<Void, Never>?

    private static let fitToCanvasJS = """
    (() => {
        const svg = document.documentElement;
        if (svg.localName !== 'svg') return;
        let box = svg.viewBox.baseVal;
        const x = box ? box.x : 0, y = box ? box.y : 0;
        const w = box && box.width || svg.width.baseVal.value, h = box && box.height || svg.height.baseVal.value;
        svg.setAttribute('viewBox', [x - w / 14, y - h / 14, w * 8 / 7, h * 8 / 7].join(' '));
        svg.setAttribute('width', '64');
        svg.setAttribute('height', '64');
        svg.style.width = '64px';
        svg.style.height = '64px';
    })()
    """

    private override init() {
        super.init()
    }

    private func obtainWebView() -> WKWebView {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let webView {
            return webView
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // アイコンは外部から届いたデータなので、スクリプトを動かさない。
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = self
        self.webView = wv
        return wv
    }

    private func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, !self.isBusy, self.waitQueue.isEmpty else { return }
            self.teardownWebView()
        }
    }

    private func teardownWebView() {
        guard let wv = webView else { return }
        wv.stopLoading()
        wv.navigationDelegate = nil
        webView = nil
    }

    private func acquireLock() async {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { cont in
            waitQueue.append(cont)
        }
    }

    private func releaseLock() {
        if !waitQueue.isEmpty {
            let next = waitQueue.removeFirst()
            next.resume()
        } else {
            isBusy = false
            scheduleIdleTeardown()
        }
    }

    func render(svgData: Data, isDarkBackground: Bool) async -> NSImage? {
        guard var svgString = String(data: svgData, encoding: .utf8),
              let rootTag = svgString.range(of: "<svg", options: .caseInsensitive) else {
            return nil
        }
        // XML の文書として読むので。名前空間の宣言を省いた SVG には補う。
        if !svgString.contains("xmlns=") {
            svgString.insert(contentsOf: #" xmlns="http://www.w3.org/2000/svg""#, at: rootTag.upperBound)
        }

        await acquireLock()
        defer { releaseLock() }

        let wv = obtainWebView()
        wv.appearance = NSAppearance(named: isDarkBackground ? .darkAqua : .aqua)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
            self.loadTimeoutTask?.cancel()
            self.loadTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.finishCurrentLoad()
            }
            // SVG をそのまま文書として読む。HTML に埋め込むと `<style>` の `:root` が `<html>` を指して
            // 白紙になり（#207）、`<img>` にすると外観の指定（`prefers-color-scheme`）が届かない。
            _ = WebKitSPI.performSafely("OffscreenSVG.load") {
                wv.load(
                    Data(svgString.utf8),
                    mimeType: "image/svg+xml",
                    characterEncodingName: "utf-8",
                    baseURL: URL(string: "about:blank")!
                )
            }
        }

        // 文書の SVG は自分の寸法で描かれるので、64pt の枠に 56pt で収める。
        // ページの JavaScript は止めたままで、ここからの指示だけが動く。
        _ = try? await wv.evaluateJavaScript(Self.fitToCanvasJS)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        snapConfig.snapshotWidth = 128

        // 白紙は描画の失敗。返すと取得できたものとして保存され、次の取得先へも進まなくなる。
        guard let snapshot = try? await wv.takeSnapshot(configuration: snapConfig),
              !FaviconImageProcessor.isBlank(snapshot) else {
            return nil
        }
        return snapshot
    }

    private func finishCurrentLoad() {
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if let cont = continuation {
            continuation = nil
            cont.resume()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishCurrentLoad()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishCurrentLoad()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishCurrentLoad()
    }
}
