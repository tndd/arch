import Foundation

public struct YouTubeHollowSlotDiagnostic: Codable, Sendable, Equatable {
    public let kind: String
    public let index: Int
    public let tag: String
    public let classes: String
    public let width: Int
    public let height: Int
    public let x: Int
    public let y: Int
    public let outline: String
    public let border: String
    public let childTags: [String]
}

public struct YouTubeLayoutAuditReport: Codable, Sendable, Equatable {
    public let hasInjectedStyle: Bool
    public let totalGridCards: Int
    public let visibleGridCards: Int
    public let hiddenGridCards: Int
    public let firstRowXPositions: [Int]
    public let anomalies: [YouTubeHollowSlotDiagnostic]

    public var isClean: Bool {
        anomalies.isEmpty
    }
}

extension AdBlockEngine {
    /// Returns a self-contained JS snippet that audits the current DOM & layout geometry in WebKit
    /// for YouTube hollow ad placeholder cards, uncollapsed section wrappers, visible ad leaks, and row column holes.
    /// Reuses `YouTubeAdRules` directly so selector definitions never drift between production blocking and layout tests.
    public static func youtubeLayoutAuditScriptSource() -> String {
        let adDescendantSelectorJSON = encodeJSON(YouTubeAdRules.feedAdChildSelectors.joined(separator: ", "))
        let standaloneAdSelectorJSON = encodeJSON(YouTubeAdRules.auditableStandaloneSelectors.joined(separator: ", "))
        let sectionBannerSelectorJSON = encodeJSON(YouTubeAdRules.sectionBannerChildSelectors.joined(separator: ", "))

        return """
        (function() {
            const AD_DESCENDANT_SELECTOR = \(adDescendantSelectorJSON);
            const STANDALONE_AD_SELECTOR = \(standaloneAdSelectorJSON);
            const SECTION_BANNER_SELECTOR = \(sectionBannerSelectorJSON);

            function isActuallyVisible(node) {
                let cur = node;
                while (cur && cur.nodeType === 1) {
                    const cs = getComputedStyle(cur);
                    if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity || '1') === 0) {
                        return false;
                    }
                    cur = cur.parentElement;
                }
                const r = node.getBoundingClientRect();
                return r.width > 2 && r.height > 2;
            }

            const anomalies = [];

            // 1. Check for any visible ad elements anywhere on the page
            const adCandidates = Array.from(document.querySelectorAll(STANDALONE_AD_SELECTOR));
            adCandidates.forEach((el, idx) => {
                if (isActuallyVisible(el)) {
                    const r = el.getBoundingClientRect();
                    const cs = getComputedStyle(el);
                    anomalies.push({
                        kind: 'visible-ad-leak',
                        index: idx,
                        tag: el.tagName.toLowerCase(),
                        classes: String(el.className || '').slice(0, 120),
                        width: Math.round(r.width),
                        height: Math.round(r.height),
                        x: Math.round(r.x),
                        y: Math.round(r.y),
                        outline: cs.outline || '',
                        border: cs.border || '',
                        childTags: []
                    });
                }
            });

            // 2. Check every grid card (ytd-rich-item-renderer) for hollow placeholder boxes
            const gridCards = Array.from(document.querySelectorAll('ytd-rich-item-renderer'));
            let visibleGridCards = 0;
            let hiddenGridCards = 0;
            const visibleTopLevelCards = [];

            gridCards.forEach((card, idx) => {
                const cs = getComputedStyle(card);
                const r = card.getBoundingClientRect();
                if (cs.display === 'none') {
                    hiddenGridCards++;
                    return;
                }
                if (r.width < 50 || r.height < 50) return;
                visibleGridCards++;

                if (!card.closest('ytd-rich-shelf-renderer') && !card.hasAttribute('is-shelf-item')) {
                    visibleTopLevelCards.push({ card, idx, r, cs });
                }

                if (card.querySelector('ytd-ghost-grid-renderer, .ghost-grid')) {
                    return;
                }

                const hasAdDescendant = !!card.querySelector(AD_DESCENDANT_SELECTOR);
                const hasHighlightBorder = card.classList.contains('ytdRichItemRendererHighlightBorder')
                    || card.classList.contains('ytd-rich-item-renderer-highlight-border');
                const hasOrganicLink = !!card.querySelector('a[href*="/watch?"], a[href*="/shorts/"], a[href*="/playlist?"], a[href*="/post/"]');

                let hasRenderedMediaOrContent = false;
                const descendants = card.querySelectorAll(
                    'img, video, canvas, ytd-thumbnail, yt-thumbnail-view-model, ytd-post-renderer, ytd-playlist-thumbnail, a[href], h3, yt-formatted-string'
                );
                for (const d of descendants) {
                    if (isActuallyVisible(d)) {
                        const dr = d.getBoundingClientRect();
                        if (dr.width >= 20 && dr.height >= 14) {
                            hasRenderedMediaOrContent = true;
                            break;
                        }
                    }
                }
                const textLen = (card.innerText || '').trim().length;
                const isVisuallyEmpty = (!hasRenderedMediaOrContent && textLen === 0)
                    || cs.visibility === 'hidden'
                    || parseFloat(cs.opacity || '1') === 0;

                if (hasAdDescendant || (hasHighlightBorder && !hasOrganicLink) || isVisuallyEmpty) {
                    const childTags = Array.from(new Set(
                        Array.from(card.querySelectorAll('*')).map(n => n.tagName.toLowerCase())
                    )).slice(0, 12);
                    anomalies.push({
                        kind: 'hollow-grid-card',
                        index: idx,
                        tag: card.tagName.toLowerCase(),
                        classes: String(card.className || '').slice(0, 120),
                        width: Math.round(r.width),
                        height: Math.round(r.height),
                        x: Math.round(r.x),
                        y: Math.round(r.y),
                        outline: cs.outline || '',
                        border: cs.border || '',
                        childTags
                    });
                }
            });

            // 3. Check ytd-rich-section-renderer for uncollapsed empty banner sections
            const sections = Array.from(document.querySelectorAll('ytd-rich-section-renderer'));
            sections.forEach((sec, idx) => {
                const cs = getComputedStyle(sec);
                if (cs.display === 'none') return;
                const r = sec.getBoundingClientRect();
                if (r.width < 100 || r.height < 24) return;
                if (sec.querySelector('ytd-rich-shelf-renderer, ytd-feed-nudge-renderer')) return;
                const hasAd = !!sec.querySelector(SECTION_BANNER_SELECTOR);
                const textLen = (sec.innerText || '').trim().length;
                if (hasAd || textLen === 0) {
                    anomalies.push({
                        kind: 'hollow-section',
                        index: idx,
                        tag: sec.tagName.toLowerCase(),
                        classes: String(sec.className || '').slice(0, 120),
                        width: Math.round(r.width),
                        height: Math.round(r.height),
                        x: Math.round(r.x),
                        y: Math.round(r.y),
                        outline: cs.outline || '',
                        border: cs.border || '',
                        childTags: []
                    });
                }
            });

            // 4. Row column-packing check on top-level grid items
            let firstRowXPositions = [];
            if (visibleTopLevelCards.length >= 2) {
                const firstTop = visibleTopLevelCards[0].r.top;
                const firstRow = visibleTopLevelCards
                    .filter(item => Math.abs(item.r.top - firstTop) < 24)
                    .sort((a, b) => a.r.left - b.r.left);
                firstRowXPositions = firstRow.map(item => Math.round(item.r.left));

                const gridContainer = visibleTopLevelCards[0].card.parentElement;
                if (gridContainer && firstRow.length >= 1) {
                    const gridRect = gridContainer.getBoundingClientRect();
                    const cardW = firstRow[0].r.width;
                    if (cardW > 0 && (firstRow[0].r.left - gridRect.left) > cardW * 0.75) {
                        anomalies.push({
                            kind: 'row-column-gap',
                            index: firstRow[0].idx,
                            tag: 'ytd-rich-item-renderer',
                            classes: 'missing-column-1',
                            width: Math.round(cardW),
                            height: Math.round(firstRow[0].r.height),
                            x: Math.round(firstRow[0].r.left),
                            y: Math.round(firstRow[0].r.top),
                            outline: '',
                            border: '',
                            childTags: []
                        });
                    }
                    for (let i = 1; i < firstRow.length; i++) {
                        const gap = firstRow[i].r.left - firstRow[i - 1].r.right;
                        if (cardW > 0 && gap > cardW * 0.75) {
                            anomalies.push({
                                kind: 'row-column-gap',
                                index: firstRow[i].idx,
                                tag: 'ytd-rich-item-renderer',
                                classes: 'missing-middle-column',
                                width: Math.round(gap),
                                height: Math.round(firstRow[i].r.height),
                                x: Math.round(firstRow[i - 1].r.right),
                                y: Math.round(firstRow[i].r.top),
                                outline: '',
                                border: '',
                                childTags: []
                            });
                        }
                    }
                }
            }

            return JSON.stringify({
                hasInjectedStyle: !!document.getElementById('arch-yt-adblock-css'),
                totalGridCards: gridCards.length,
                visibleGridCards,
                hiddenGridCards,
                firstRowXPositions,
                anomalies
            });
        })()
        """
    }

    public static func decodeYouTubeLayoutAudit(_ json: String) -> YouTubeLayoutAuditReport? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(YouTubeLayoutAuditReport.self, from: data)
    }
}
