import Foundation

/// Document-start & document-end support scripts injected into `WKContentWorld.defaultClient`
/// for media overlay recovery (#35), media playback observation (#82), client error diagnostics
/// & immutable script/image retries (#130), and live favicon discovery.
///
/// 各機能の JS 定義は以下の機能別拡張ファイルに分割されている (#150):
/// - `PageSupportScripts+VideoOverlay.swift`
/// - `PageSupportScripts+MediaObserver.swift`
/// - `PageSupportScripts+DiagnosticsAndRetry.swift`
public enum PageSupportScripts {
    public static let faviconExtractorJS: String = """
    (function() {
        let lastSent = '';
        function pickBestIcon() {
            const links = Array.from(document.querySelectorAll('link[rel~="icon"]'));
            if (!links.length) return;
            const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
            let bestHref = '';
            let bestScore = -999;

            for (const link of links) {
                const href = link.href;
                if (!href || !href.startsWith('http')) continue;
                const rel = (link.getAttribute('rel') || '').toLowerCase();
                if (rel.includes('mask-icon') || rel.includes('apple-touch-icon')) continue;
                const type = (link.getAttribute('type') || '').toLowerCase();
                const media = (link.getAttribute('media') || '').toLowerCase();
                const lower = href.toLowerCase();

                let score = 10;
                if (type.includes('svg') || lower.endsWith('.svg')) score += 40;
                else if (type.includes('png') || lower.endsWith('.png')) score += 25;
                if (media.includes('dark')) score += prefersDark ? 60 : -50;
                if (media.includes('light')) score += prefersDark ? -30 : 60;
                if (lower.includes('dark')) score += prefersDark ? 20 : -20;

                if (score > bestScore) {
                    bestScore = score;
                    bestHref = href;
                }
            }

            if (bestHref && bestHref !== lastSent) {
                lastSent = bestHref;
                try {
                    window.webkit?.messageHandlers?.archFavicon?.postMessage({
                        host: window.location.hostname || '',
                        href: bestHref
                    });
                } catch (_) {}
            }
        }

        let debounceTimer = null;
        function schedulePickIcon() {
            if (document.hidden) return;
            if (debounceTimer) return;
            debounceTimer = setTimeout(() => {
                debounceTimer = null;
                pickBestIcon();
            }, 250);
        }

        function isIconLinkNode(node) {
            if (!node || node.nodeType !== 1 || node.tagName !== 'LINK') return false;
            const rel = (node.getAttribute('rel') || '').toLowerCase();
            return rel.includes('icon');
        }

        pickBestIcon();
        setTimeout(pickBestIcon, 600);
        if (document.head) {
            const obs = new MutationObserver((records) => {
                for (let i = 0; i < records.length; i++) {
                    const r = records[i];
                    if (r.type === 'attributes') {
                        if (isIconLinkNode(r.target)) {
                            schedulePickIcon();
                            return;
                        }
                        continue;
                    }
                    for (let j = 0; j < r.addedNodes.length; j++) {
                        if (isIconLinkNode(r.addedNodes[j])) {
                            schedulePickIcon();
                            return;
                        }
                    }
                }
            });
            obs.observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ['href', 'rel'] });
        }
    })();
    """
}
