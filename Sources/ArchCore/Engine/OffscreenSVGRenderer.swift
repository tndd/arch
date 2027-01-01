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
        guard let svgString = String(data: svgData, encoding: .utf8),
              svgString.lowercased().contains("<svg") else {
            return nil
        }

        await acquireLock()
        defer { releaseLock() }

        let wv = obtainWebView()
        wv.appearance = NSAppearance(named: isDarkBackground ? .darkAqua : .aqua)

        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
            html, body {
                margin: 0;
                padding: 0;
                width: 64px;
                height: 64px;
                background: transparent !important;
                overflow: hidden;
                display: flex;
                align-items: center;
                justify-content: center;
            }
            svg {
                width: 56px;
                height: 56px;
                max-width: 56px;
                max-height: 56px;
                display: block;
            }
        </style>
        </head>
        <body>\(svgString)</body>
        </html>
        """

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
            self.loadTimeoutTask?.cancel()
            self.loadTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.finishCurrentLoad()
            }
            _ = WebKitSPI.performSafely("OffscreenSVG.loadHTML") {
                wv.loadHTMLString(html, baseURL: nil)
            }
        }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        snapConfig.snapshotWidth = 128

        return try? await wv.takeSnapshot(configuration: snapConfig)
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
