import AppKit
import Foundation
@preconcurrency import WebKit

@MainActor
extension ManagedWebTab {
    public func clearFindInPage() {
        WebKitSPI.performSafely("clearFindInPage") {
            webView.evaluateJavaScript(
                "CSS.highlights?.delete('arch-hit'); CSS.highlights?.delete('arch-current'); window.__archFind = null; document.getElementById('arch-find-style')?.remove()",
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
        let empty = PageFindResult(matchFound: false, currentIndex: 0, totalMatches: 0)
        guard let data = try? JSONEncoder().encode(trimmed),
              let literal = String(data: data, encoding: .utf8) else { return empty }
        // ページのDOMとユーザーの選択を変えずに強調表示する。
        let js = #"""
        (() => {
            const query = \#(literal), back = \#(backwards ? "true" : "false");
            if (!document.body) return;
            const hits = [], groups = [];
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            let node, last;
            while ((node = walker.nextNode())) {
                const el = node.parentElement;
                if (!el || el.closest('script,style,template,noscript,textarea,select') ||
                    !el.checkVisibility({visibilityProperty:true,opacityProperty:true})) continue;
                let block = el;
                while (block.parentElement && ['inline','contents'].includes(getComputedStyle(block).display))
                    block = block.parentElement;
                if (last !== block) groups.push({text:'', nodes:[]});
                last = block;
                const group = groups[groups.length - 1];
                group.nodes.push({node, start:group.text.length});
                group.text += node.data;
            }
            const pattern = new RegExp(query.replace(/[.*+?^{}()|[\]\\$]/g,'\\$&'), 'giu');
            for (const group of groups) {
                let i = 0;
                const nodes = group.nodes;
                for (const match of group.text.matchAll(pattern)) {
                    const end = match.index + match[0].length;
                    while (nodes[i+1]?.start <= match.index) i++;
                    const r = new Range();
                    r.setStart(nodes[i].node, match.index - nodes[i].start);
                    while (nodes[i+1]?.start < end) i++;
                    r.setEnd(nodes[i].node, end - nodes[i].start);
                    if (r.getClientRects().length) hits.push(r);
                }
            }
            let style = document.getElementById('arch-find-style');
            if (!style) {
                style = document.createElement('style');
                style.id = 'arch-find-style';
                style.textContent = '::highlight(arch-hit){background:#ffe053;color:#171204}::highlight(arch-current){background:#cc3700;color:white;text-decoration:underline}';
                document.head.append(style);
            }
            const total = hits.length, old = window.__archFind;
            const index = total === 0 ? -1 : old?.query === query ?
                (old.index + total + (back ? -1 : 1)) % total : back ? total - 1 : 0;
            window.__archFind = {query,index};
            const all = new Highlight();
            for (const r of hits) all.add(r);
            CSS.highlights.set('arch-hit', all);
            CSS.highlights.delete('arch-current');
            if (total) {
                const hit = hits[index], active = new Highlight(hit);
                active.priority = 1;
                CSS.highlights.set('arch-current', active);
                hit.startContainer.parentElement.scrollIntoView({block:'nearest',inline:'nearest'});
                const rect = hit.getBoundingClientRect();
                if (rect.top < 0 || rect.bottom > innerHeight) window.scrollBy(0, rect.top - innerHeight/2);
            }
            return JSON.stringify({current:index+1,total});
        })()
        """#
        guard let raw = try? await evaluateJSInClientWorld(js),
              let obj = try? JSONDecoder().decode([String:Int].self, from: Data(raw.utf8)),
              let current = obj["current"], let total = obj["total"] else { return empty }
        return PageFindResult(matchFound: total > 0, currentIndex: current, totalMatches: total)
    }

    public func resolveWebAuthnRequest(requestId: String, resultJSON: String) {
        // 依頼元の窓が閉じられた、または別のサイトへ移っていたら返答は捨てる。
        guard let source = webAuthnSources.removeValue(forKey: requestId),
              let target = source.webView,
              WebAuthnOriginPolicy.origin(of: target.url) == source.origin
                || (target !== webView && target.url?.scheme == "about") else { return }
        sendWebAuthnResult(requestId: requestId, resultJSON: resultJSON, to: target)
        if target !== webView, presentPopupsVisibly {
            target.window?.makeKeyAndOrderFront(nil)
        }
    }

    internal func sendWebAuthnResult(requestId: String, resultJSON: String, to target: WKWebView) {
        guard let idData = try? JSONEncoder().encode(requestId),
              let idLiteral = String(data: idData, encoding: .utf8) else { return }
        let js = "window.__archWebAuthnResolve && window.__archWebAuthnResolve(\(idLiteral), \(resultJSON));"
        WebKitSPI.ensureResumed(target) { [weak target] in
            target?.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// 確認画面はブラウザ本体の窓に出るため、子窓からの依頼では隠れないよう本体を前に出す。
    internal func registerWebAuthnRequest(_ requestId: String, origin: String, from source: WKWebView) {
        webAuthnSources[requestId] = WebAuthnRequestSource(webView: source, origin: origin)
        if source !== webView, presentPopupsVisibly {
            webView.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// `host` のページが表示されているときだけ入力する。入力までの間に別サイトへ移った場合に渡さないため。
    /// 暗号化されていないページには入力しない (`CredentialFillPolicy`)。
    public func fillCredentials(username: String, password: String, onHost host: String? = nil) {
        guard let uData = try? JSONEncoder().encode(username),
              let pData = try? JSONEncoder().encode(password),
              let uLit = String(data: uData, encoding: .utf8),
              let pLit = String(data: pData, encoding: .utf8),
              let hData = try? JSONEncoder().encode(host),
              let hLit = String(data: hData, encoding: .utf8) else { return }
        let js = """
        (() => {
            const host = \(hLit);
            if (host !== null && location.hostname !== host) return;
        \(CredentialFillPolicy.pageCheckJS)
            window.__archFillCredentials?.(\(uLit), \(pLit));
        })();
        """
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

internal struct WebAuthnRequestSource {
    weak var webView: WKWebView?
    let origin: String
}
