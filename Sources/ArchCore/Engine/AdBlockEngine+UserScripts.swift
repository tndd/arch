import Foundation

extension AdBlockEngine {
    // MARK: - User Script Generation

    /// Legacy combined script wrapper (retained for unit tests). Live tabs use the world-isolated
    /// `youtubePageUserScriptSource` (`.page`) + `generalCosmeticClientScriptSource` (`.defaultClient`)
    /// so `window.webkit.messageHandlers` is never exposed to websites.
    public static func cosmeticUserScriptSource(settings: AdBlockSettings, compiled: CompiledAdBlockRules) -> String {
        guard settings.isEnabled else { return "" }
        let yt = youtubePageUserScriptSource(settings: settings, compiled: compiled, eventChannel: "arch-adblock-yt")
        let general = generalCosmeticClientScriptSource(settings: settings, compiled: compiled, eventChannel: "arch-adblock-yt")
        return yt + "\n" + general
    }

    /// Runs 100% in `WKContentWorld.defaultClient` (completely invisible to page JS).
    /// Relays YouTube blocked counts from `eventChannel` and applies generic cosmetic filters on non-YouTube pages
    /// using an anonymous stylesheet + private `WeakSet` telemetry (writing zero `data-arch-*` attributes into the DOM).
    public static func generalCosmeticClientScriptSource(
        settings: AdBlockSettings,
        compiled: CompiledAdBlockRules,
        eventChannel: String
    ) -> String {
        guard settings.isEnabled else {
            return ""
        }

        let disabledJSON = encodeJSON(settings.normalizedDisabledDomains)
        let selectorsJSON = encodeJSON(compiled.cosmeticSelectors)
        let exemptions = globalCosmeticExemptDomains.map { String($0.dropFirst()) }
        let custom = parseCustomFilters(settings.customFilters).compactMap { rule -> String? in
            if case .globalCosmetic(let selector) = rule { return selector }
            return nil
        }
        let domainSelectorsJSON = encodeJSON(compiled.domainCosmeticSelectors)
        let channelJSON = encodeJSON(eventChannel)

        return """
        (function() {
            const host = (window.location.hostname || '').toLowerCase().replace(/^www\\./, '').replace(/\\.+$/, '');
            if (!host) return;

            const disabledDomains = \(disabledJSON);
            for (let i = 0; i < disabledDomains.length; i++) {
                const d = disabledDomains[i];
                if (host === d || host.endsWith('.' + d)) return;
            }

            let blockedCount = 0;
            function reportBlocked(delta) {
                if (delta <= 0) return;
                blockedCount += delta;
                try {
                    window.webkit?.messageHandlers?.archAdBlock?.postMessage({ blocked: blockedCount });
                } catch (_) {}
            }

            // Relay YouTube ad-block telemetry from .page without exposing window.webkit to .page
            const eventChannel = \(channelJSON);
            document.addEventListener(eventChannel, (e) => {
                try {
                    const parsed = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                    if (parsed && typeof parsed.blocked === 'number') {
                        blockedCount = Math.max(blockedCount, parsed.blocked);
                        window.webkit?.messageHandlers?.archAdBlock?.postMessage({ blocked: blockedCount });
                    }
                } catch (_) {}
            });

            const isYouTube = (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be');
            if (isYouTube) return;

            // =================================================================
            // General Cosmetic Filter Engine (DOM-attribute-free stealth mode)
            // =================================================================
            const globalSelectors = \(selectorsJSON);
            const domainMap = \(domainSelectorsJSON);
            const exempt = \(encodeJSON(exemptions)).some(d => host === d || host.endsWith('.' + d));
            let candidateSelectors = exempt ? \(encodeJSON(custom)) : globalSelectors.slice();
            // O(label depth) host suffix lookup instead of scanning all ~690 entries in domainMap.
            let probe = host;
            while (probe) {
                if (Object.prototype.hasOwnProperty.call(domainMap, probe)) {
                    candidateSelectors = candidateSelectors.concat(domainMap[probe]);
                }
                const dot = probe.indexOf('.');
                if (dot === -1) break;
                probe = probe.slice(dot + 1);
            }
            if (candidateSelectors.length === 0) return;

            // Validate selectors via CSS.supports (O(1), zero DOM traversal) with fallback for older engines
            function isValidCSSSelector(sel) {
                if (!sel || sel.includes('{') || sel.includes('}')) return false;
                try {
                    if (typeof CSS !== 'undefined' && typeof CSS.supports === 'function') {
                        return CSS.supports('selector(' + sel + ')');
                    }
                    document.querySelector(sel + ', _');
                    return true;
                } catch (_) {
                    return false;
                }
            }

            let validSelectors = candidateSelectors;
            let combinedSelector = validSelectors.join(', ');
            if (!isValidCSSSelector(combinedSelector)) {
                validSelectors = candidateSelectors.filter(isValidCSSSelector);
                if (validSelectors.length === 0) return;
                combinedSelector = validSelectors.join(', ');
            }

            let styleNode = null;
            function ensureCosmeticStyle() {
                if (styleNode && styleNode.isConnected) return;
                const mount = document.head || document.documentElement;
                if (!mount) return;
                styleNode = document.createElement('style');
                styleNode.textContent = validSelectors.map((s) => `${s} { display: none !important; }`).join('\\n');
                mount.appendChild(styleNode);
            }

            const countedElements = new WeakSet();
            function countHiddenOnce() {
                ensureCosmeticStyle();
                let newlyHidden = 0;
                try {
                    const nodes = document.querySelectorAll(combinedSelector);
                    for (const el of nodes) {
                        if (!countedElements.has(el)) {
                            countedElements.add(el);
                            newlyHidden++;
                        }
                    }
                } catch (_) {}
                if (newlyHidden > 0) {
                    reportBlocked(newlyHidden);
                }
            }

            ensureCosmeticStyle();
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', countHiddenOnce, { once: true });
            } else {
                countHiddenOnce();
            }
            window.addEventListener('load', () => {
                if (!document.hidden) {
                    setTimeout(countHiddenOnce, 1000);
                }
            }, { once: true });

            // Only re-mount <style> if a framework replaces <head> children — NEVER observe
            // document.body subtree mutations or run periodic querySelectorAll sweeps on SPAs.
            const headTarget = document.head || document.documentElement;
            if (headTarget) {
                const headObserver = new MutationObserver(() => {
                    if (!styleNode || !styleNode.isConnected) {
                        ensureCosmeticStyle();
                    }
                });
                headObserver.observe(headTarget, { childList: true, subtree: false });
            }
        })();
        """
    }

}
