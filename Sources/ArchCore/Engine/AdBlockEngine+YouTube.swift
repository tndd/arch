import Foundation

extension AdBlockEngine {
    /// Runs in `.page` world ONLY on `youtube.com` / `youtu.be` (returns immediately on line 1 for all other sites).
    /// Never accesses `window.webkit`; forwards blocked counts to `.defaultClient` via a private `CustomEvent`.
    public static func youtubePageUserScriptSource(
        settings: AdBlockSettings,
        compiled: CompiledAdBlockRules? = nil,
        eventChannel: String
    ) -> String {
        guard settings.isEnabled, settings.blockAds else {
            return ""
        }

        let disabledJSON = encodeJSON(settings.normalizedDisabledDomains)
        let channelJSON = encodeJSON(eventChannel)
        let feedAdKeysJSON = encodeJSON(YouTubeAdRules.feedAdRendererKeys)
        let feedAdRegexPattern = "\"(" + YouTubeAdRules.feedAdRendererKeys.joined(separator: "|") + ")\""

        // Merge built-in YouTube selectors with any user-defined `youtube.com` / `youtu.be` custom cosmetic rules
        // (excluding `#player-ads` honeypot so custom rules cannot accidentally trip YouTube's bait check).
        var cssSelectors = YouTubeAdRules.allCosmeticSelectors
        if let domainMap = compiled?.domainCosmeticSelectors {
            for ytDomain in ["youtube.com", "youtu.be"] {
                if let customSels = domainMap[ytDomain] {
                    for s in customSels where !s.contains("#player-ads") && !cssSelectors.contains(s) {
                        cssSelectors.append(s)
                    }
                }
            }
        }
        let allCSSSelectorsJSON = encodeJSON(cssSelectors)
        let feedChildSelectorJSON = encodeJSON(YouTubeAdRules.feedAdChildSelectors.joined(separator: ", "))
        let sectionChildSelectorJSON = encodeJSON(YouTubeAdRules.sectionBannerChildSelectors.joined(separator: ", "))

        let prelude = """
        (function() {
            const host = (window.location.hostname || '').toLowerCase().replace(/^www\\./, '').replace(/\\.+$/, '');
            const isYouTube = (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be');
            if (!isYouTube) return;

            const disabledDomains = \(disabledJSON);
            for (let i = 0; i < disabledDomains.length; i++) {
                const d = disabledDomains[i];
                if (host === d || host.endsWith('.' + d)) return;
            }

            const eventChannel = \(channelJSON);
            let blockedCount = 0;
            function reportBlocked(delta) {
                if (delta <= 0) return;
                blockedCount += delta;
                try {
                    document.dispatchEvent(new CustomEvent(eventChannel, {
                        detail: JSON.stringify({ blocked: blockedCount })
                    }));
                } catch (_) {}
            }

            // =================================================================
            // 1. Stealth Builtin Masking ([native code] preservation)
            // =================================================================
            const nativeToStringMap = new WeakMap();
            const origFnToString = Function.prototype.toString;
            function maskNative(fn, name) {
                nativeToStringMap.set(fn, `function ${name}() { [native code] }`);
                return fn;
            }
            try {
                const wrappedToString = function toString() {
                    if (nativeToStringMap.has(this)) return nativeToStringMap.get(this);
                    return origFnToString.apply(this, arguments);
                };
                nativeToStringMap.set(wrappedToString, 'function toString() { [native code] }');
                Function.prototype.toString = wrappedToString;
            } catch (_) {}

            // =================================================================
            // 2. Anti-Stall Promise Trap & 17s Timer Collapse (uBO parity)
            // =================================================================
            try {
                const origThen = Promise.prototype.then;
                const safeThenFns = new WeakSet();
                const noopFn = function() {};
                Promise.prototype.then = maskNative(function then(onFulfilled, onRejected) {
                    if (typeof onFulfilled === 'function' && !safeThenFns.has(onFulfilled)) {
                        if (origFnToString.call(onFulfilled).includes('onAbnormalityDetected')) {
                            return origThen.call(this, noopFn, onRejected);
                        }
                        safeThenFns.add(onFulfilled);
                    }
                    return origThen.call(this, onFulfilled, onRejected);
                }, 'then');
            } catch (_) {}

            try {
                const origSetTimeout = window.setTimeout;
                const boostedSetTimeout = maskNative(function setTimeout(fn, delay, ...rest) {
                    if (typeof fn === 'function' && typeof delay === 'number' && delay >= 16500 && delay <= 17500) {
                        try {
                            if (origFnToString.call(fn).includes('[native code]')) {
                                return origSetTimeout.call(this, fn, Math.max(1, Math.round(delay * 0.001)), ...rest);
                            }
                        } catch (_) {}
                    }
                    return origSetTimeout.call(this, fn, delay, ...rest);
                }, 'setTimeout');
                window.setTimeout = boostedSetTimeout;
            } catch (_) {}

        """
        return [
            prelude,
            youtubePruningScript(feedAdKeysJSON: feedAdKeysJSON, feedAdRegexPattern: feedAdRegexPattern),
            youtubeStallRecoveryScript(),
            youtubeResponseScript(),
            youtubePageAdScript(allCSSSelectorsJSON: allCSSSelectorsJSON, feedChildSelectorJSON: feedChildSelectorJSON, sectionChildSelectorJSON: sectionChildSelectorJSON)
        ].joined(separator: "\n")
    }
}
