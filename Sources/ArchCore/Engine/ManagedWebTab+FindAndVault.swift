import AppKit
import Foundation
@preconcurrency import WebKit

@MainActor
extension ManagedWebTab {
    public func clearFindInPage() {
        WebKitSPI.performSafely("clearFindInPage") {
            let config = WKFindConfiguration()
            webView.find("", configuration: config) { _ in }
            webView.evaluateJavaScript(
                "try { window.getSelection()?.removeAllRanges(); } catch (_) {}",
                in: nil,
                in: .defaultClient,
                completionHandler: nil
            )
        }
    }

    public func focusWebView() {
        webView.window?.makeFirstResponder(webView)
    }

    public func findInPage(query: String, backwards: Bool = false) async -> PageFindResult {
        let trimmed = query
        guard !trimmed.isEmpty else {
            clearFindInPage()
            return PageFindResult(matchFound: false, currentIndex: 0, totalMatches: 0)
        }
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            await WebKitSPI.ensureResumedAsync(webView)
        }

        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true

        let matchFound: Bool = await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("findInPage") {
                webView.find(trimmed, configuration: config) { result in
                    continuation.resume(returning: result.matchFound)
                }
            }
            if !dispatched {
                continuation.resume(returning: false)
            }
        }

        let counts = await countPageFindMatches(query: trimmed)
        let total = matchFound ? max(counts.total, 1) : counts.total
        let current: Int
        if !matchFound || total == 0 {
            current = 0
        } else if counts.current > 0 {
            current = min(counts.current, total)
        } else {
            current = 1
        }
        return PageFindResult(matchFound: matchFound, currentIndex: current, totalMatches: total)
    }

    private func countPageFindMatches(query: String) async -> (current: Int, total: Int) {
        guard let encoded = try? JSONEncoder().encode(query),
              let literal = String(data: encoded, encoding: .utf8) else {
            return (0, 0)
        }
        let js = """
        (() => {
            const needle = (\(literal)).toLowerCase();
            if (!needle || !document.body) return JSON.stringify({ current: 0, total: 0 });
            const sel = window.getSelection();
            const selRange = (sel && sel.rangeCount > 0) ? sel.getRangeAt(0) : null;
            const skipTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA']);
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            let total = 0;
            let current = 0;
            let node;
            while ((node = walker.nextNode())) {
                const parent = node.parentElement;
                if (!parent || skipTags.has(parent.tagName)) continue;
                if (parent.offsetParent === null && parent !== document.body && getComputedStyle(parent).display === 'none') continue;
                const text = (node.nodeValue || '').toLowerCase();
                if (!text) continue;
                let pos = 0;
                while ((pos = text.indexOf(needle, pos)) !== -1) {
                    total++;
                    if (current === 0 && selRange && selRange.startContainer === node && pos === selRange.startOffset) {
                        current = total;
                    }
                    pos += needle.length;
                }
            }
            return JSON.stringify({ current, total });
        })();
        """
        guard let raw = try? await evaluateJSInClientWorld(js, wakeIfSuspended: false),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Int] else {
            return (0, 0)
        }
        return (obj["current"] ?? 0, obj["total"] ?? 0)
    }

    public func resolveWebAuthnRequest(requestId: String, resultJSON: String) {
        guard let idData = try? JSONEncoder().encode(requestId),
              let idLiteral = String(data: idData, encoding: .utf8) else { return }
        let js = "window.__archWebAuthnResolve && window.__archWebAuthnResolve(\(idLiteral), \(resultJSON));"
        evaluateClientScriptWhenResumed(js)
    }

    public func fillCredentials(username: String, password: String) {
        guard let uData = try? JSONEncoder().encode(username),
              let pData = try? JSONEncoder().encode(password),
              let uLit = String(data: uData, encoding: .utf8),
              let pLit = String(data: pData, encoding: .utf8) else { return }
        let js = "window.__archFillCredentials && window.__archFillCredentials(\(uLit), \(pLit));"
        evaluateClientScriptWhenResumed(js)
    }

    internal func setupObservations() {
        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let newTitle = self.webView.title, !newTitle.isEmpty {
                        self.runtime.title = newTitle
                        self.onMetadataChanged?(self.tabID, newTitle, nil)
                    }
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let newURL = self.webView.url
                    self.runtime.url = newURL
                    if let urlString = newURL?.absoluteString {
                        self.onMetadataChanged?(self.tabID, nil, urlString)
                        self.scheduleSettledSnapshotCapture()
                    }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.isLoading = self.webView.isLoading
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.estimatedProgress = self.webView.estimatedProgress
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.canGoBack = self.webView.canGoBack
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.runtime.canGoForward = self.webView.canGoForward
                }
            }
        ]
    }

}
