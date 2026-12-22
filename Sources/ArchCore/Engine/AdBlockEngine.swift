import CryptoKit
import Foundation
import WebKit

public struct CompiledAdBlockRules: Sendable {
    /// The rules split into per-list JSON documents, each small enough
    /// for `WKContentRuleListStore` to compile. WebKit refuses the full
    /// ~150k-rule set as a single list, so compilation consumes these
    /// chunks. Within a chunk, a source list's exceptions always follow
    /// its blocks (and are repeated in every chunk of that source),
    /// because `ignore-previous-rules` only cancels rules in the same
    /// list.
    public let contentRuleListJSONChunks: [String]
    public let cosmeticSelectors: [String]
    public let domainCosmeticSelectors: [String: [String]]
    public let ruleCount: Int

    /// Every rule from every chunk as one JSON document, merged on
    /// demand. Production code only ever compiles the chunks; this
    /// combined form exists for tests and diagnostics, so it is computed
    /// lazily instead of being serialized on every rule build (the merge
    /// of ~150k rules cost seconds on the launch path).
    public var contentRuleListJSON: String {
        var bodies: [String] = []
        for chunk in contentRuleListJSONChunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { continue }
            let inner = trimmed.dropFirst().dropLast()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty {
                bodies.append(String(inner))
            }
        }
        return "[" + bodies.joined(separator: ",") + "]"
    }

    /// Placeholder used until the first background rule build lands.
    public static let empty = CompiledAdBlockRules(
        contentRuleListJSONChunks: [],
        cosmeticSelectors: [],
        domainCosmeticSelectors: [:],
        ruleCount: 0
    )
}

internal enum ParsedCustomFilter: Equatable {
    case globalCosmetic(selector: String)
    case domainCosmetic(domains: [String], selector: String)
    case networkBlock(domainOrPath: String, thirdPartyOnly: Bool)
}

public enum AdBlockEngine {
    public static let ruleListIdentifier = "dev.arch.adblocker.rules.v8"

    /// Bundled EasyPrivacy rules known to break authentication / initialization flows on
    /// web apps (e.g. Muse auth events) without blocking user-facing ads.
    public static let excludedBundledNetworkURLFilterSubstrings: [String] = [
        "muse\\.ai/api/auth/caa-events"
    ]

    /// Heavy SPA / productivity web apps exempted from the 13k+ global `css-display-none`
    /// stylesheet injection so WebKit skips matching thousands of generic ad selectors on
    /// every DOM mutation (YouTube is also excluded for anti-adblock bait protection).
    public static let globalCosmeticExemptDomains: [String] = [
        "*youtube.com",
        "*youtu.be",
        "*gemini.google.com",
        "*mail.google.com",
        "*docs.google.com",
        "*drive.google.com",
        "*calendar.google.com",
        "*meet.google.com",
        "*muse.ai",
        "*github.com",
        "*claude.ai",
        "*chatgpt.com",
        "*notion.so",
        "*linear.app",
        "*figma.com",
        "*slack.com"
    ]

    // The ad / tracker / cosmetic lists are no longer hardcoded here.
    // They are converted at build time from EasyList, EasyPrivacy, and
    // Fanboy Annoyances (plus the Japanese supplement files) by
    // `scripts/convert_adblock_lists.py` and loaded from bundled
    // resources via `BundledAdBlockLists`.

    /// Derived directly from `YouTubeAdRules.allCosmeticSelectors` so Swift, `.page` CSS, and `YouTubeLayoutAudit` share one definition.
    public static var youtubeCosmeticSelectors: [String] {
        YouTubeAdRules.allCosmeticSelectors
    }

    // MARK: - Rule Parsing & Compilation

    internal static func parseCustomFilters(_ rawText: String) -> [ParsedCustomFilter] {
        var parsed: [ParsedCustomFilter] = []
        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("# ") || line == "#" || line.contains("#@#") {
                continue
            }

            if let range = line.range(of: "##") {
                let domainPrefix = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let selector = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !selector.isEmpty else { continue }
                if domainPrefix.isEmpty {
                    parsed.append(.globalCosmetic(selector: selector))
                } else {
                    let domains = domainPrefix
                        .split(separator: ",")
                        .map { AdBlockSettings.normalizeHost(String($0)) }
                        .filter { !$0.isEmpty && $0.allSatisfy(\.isASCII) }
                    if !domains.isEmpty {
                        parsed.append(.domainCosmetic(domains: domains, selector: selector))
                    }
                }
            } else if line.hasPrefix("||") {
                var target = String(line.dropFirst(2))
                for delimiter: Character in ["^", "$", "/"] {
                    if let idx = target.firstIndex(of: delimiter) {
                        target = String(target[..<idx])
                    }
                }
                let normalized = AdBlockSettings.normalizeHost(target)
                if !normalized.isEmpty, normalized.allSatisfy(\.isASCII) {
                    parsed.append(.networkBlock(domainOrPath: normalized, thirdPartyOnly: false))
                }
            } else if !line.contains(" "), !line.contains("#"), line.contains("."), line.allSatisfy(\.isASCII) {
                parsed.append(.networkBlock(domainOrPath: line.lowercased(), thirdPartyOnly: true))
            }
        }
        return parsed
    }

    internal static func hasBalancedCSSDelimiters(_ selector: String) -> Bool {
        var squareDepth = 0
        var parenDepth = 0
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for ch in selector {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if inSingleQuote {
                if ch == "'" { inSingleQuote = false }
                continue
            }
            if inDoubleQuote {
                if ch == "\"" { inDoubleQuote = false }
                continue
            }
            switch ch {
            case "'": inSingleQuote = true
            case "\"": inDoubleQuote = true
            case "[": squareDepth += 1
            case "]":
                squareDepth -= 1
                if squareDepth < 0 { return false }
            case "(": parenDepth += 1
            case ")":
                parenDepth -= 1
                if parenDepth < 0 { return false }
            case "{", "}":
                return false
            default:
                break
            }
        }
        return !inSingleQuote && !inDoubleQuote && squareDepth == 0 && parenDepth == 0
    }

    internal static func isWebKitContentBlockerCSSCompatible(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed.allSatisfy(\.isASCII)
            && !trimmed.contains(":has(")
            && hasBalancedCSSDelimiters(trimmed)
    }

    public static func buildRules(from settings: AdBlockSettings) -> CompiledAdBlockRules {
        guard settings.isEnabled else {
            return .empty
        }

        let unlessDomains = settings.normalizedDisabledDomains.map { "*\($0)" }

        // Only the total count of bundled rules is tracked; the combined
        // rule array itself is never materialized (it existed solely to
        // serialize the combined JSON, which is now derived from the
        // chunks on demand).
        var bundledRuleCount = 0
        var tailRules: [[String: Any]] = []
        var bundledChunks: [[[String: Any]]] = []
        var cosmeticSelectors: [String] = []
        var domainCosmeticSelectors: [String: [String]] = [:]

        func makeURLFilter(for domainOrPath: String) -> String {
            let escaped = escapeForWebKitRegex(domainOrPath)
            if domainOrPath.contains("/") {
                return "^https?://([^/]+\\.)?\(escaped)"
            }
            return "^https?://([^/]+\\.)?\(escaped)[:/]"
        }

        func appendNetworkBlock(_ domainOrPath: String, thirdPartyOnly: Bool) {
            let clean = domainOrPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, clean.allSatisfy(\.isASCII) else { return }
            var trigger: [String: Any] = [
                "url-filter": makeURLFilter(for: clean)
            ]
            if thirdPartyOnly {
                trigger["load-type"] = ["third-party"]
            }
            var excluded = unlessDomains
            if thirdPartyOnly, YouTubeAdRules.canaryDomains.contains(clean) {
                for ytHost in ["*youtube.com", "*youtu.be"] where !excluded.contains(ytHost) {
                    excluded.append(ytHost)
                }
            }
            if !excluded.isEmpty {
                trigger["unless-domain"] = excluded
            }
            tailRules.append([
                "trigger": trigger,
                "action": ["type": "block"]
            ])
        }

        func appendCSSHide(_ selector: String, ifDomains: [String]? = nil, extraUnlessDomains: [String] = []) {
            let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII) else { return }
            var trigger: [String: Any] = [
                "url-filter": ".*"
            ]
            if let ifDomains {
                guard !ifDomains.isEmpty else { return }
                trigger["if-domain"] = ifDomains
            } else {
                var excluded = unlessDomains
                for d in extraUnlessDomains where !excluded.contains(d) {
                    excluded.append(d)
                }
                if !excluded.isEmpty {
                    trigger["unless-domain"] = excluded
                }
            }
            tailRules.append([
                "trigger": trigger,
                "action": [
                    "type": "css-display-none",
                    "selector": trimmed
                ]
            ])
        }

        // Bundled converted lists are emitted as per-source segments:
        // within a segment every exception lands after the blocks it can
        // cancel (WebKit's ignore-previous-rules only cancels rules above
        // it in the same list). For chunking, a segment becomes chunks of
        // at most `maxRulesPerList` block rules, each chunk followed by
        // the source's full exception set so the cancellation works in
        // every chunk. The user's disabled domains are layered into each
        // bundled rule's unless-domain here; custom filters are appended
        // afterwards as tail rules.
        let maxRulesPerList = 40_000
        var bundledGlobalCosmetic: [String] = []
        var bundledDomainCosmetic: [String: [String]] = [:]

        func emitBundledSegment(blocks: [[String: Any]], exceptions: [[String: Any]]) {
            bundledRuleCount += blocks.count + exceptions.count
            if blocks.isEmpty {
                if !exceptions.isEmpty {
                    bundledChunks.append(exceptions)
                }
                return
            }
            var index = 0
            while index < blocks.count {
                let slice = Array(blocks[index..<min(index + maxRulesPerList, blocks.count)])
                bundledChunks.append(slice + exceptions)
                index += maxRulesPerList
            }
        }

        func collectBundledNetwork(_ name: String) {
            var blocks: [[String: Any]] = []
            var exceptions: [[String: Any]] = []
            for original in BundledAdBlockLists.networkRules(name) {
                var rule = original
                if let trigger = rule["trigger"] as? [String: Any],
                   let urlFilter = trigger["url-filter"] as? String,
                   excludedBundledNetworkURLFilterSubstrings.contains(where: { urlFilter.contains($0) }) {
                    continue
                }
                if !unlessDomains.isEmpty,
                   var trigger = rule["trigger"] as? [String: Any] {
                    if var ifDomains = trigger["if-domain"] as? [String] {
                        // WebKit rejects any trigger that combines
                        // if-domain with unless-domain, so the disabled
                        // domains cannot be layered into such a rule.
                        // Remove them from if-domain instead, and drop
                        // the rule when no enabled domain remains.
                        let disabledPatterns = Set(unlessDomains)
                        ifDomains.removeAll { disabledPatterns.contains($0) }
                        if ifDomains.isEmpty {
                            continue
                        }
                        trigger["if-domain"] = ifDomains
                        rule["trigger"] = trigger
                    } else {
                        var excluded = trigger["unless-domain"] as? [String] ?? []
                        for d in unlessDomains where !excluded.contains(d) {
                            excluded.append(d)
                        }
                        trigger["unless-domain"] = excluded
                        rule["trigger"] = trigger
                    }
                }
                if let action = rule["action"] as? [String: Any],
                   action["type"] as? String == "ignore-previous-rules" {
                    exceptions.append(rule)
                } else {
                    blocks.append(rule)
                }
            }
            emitBundledSegment(blocks: blocks, exceptions: exceptions)
        }

        func collectBundledCosmetic(_ name: String, includeGlobal: Bool = true) {
            let set = BundledAdBlockLists.cosmetic(name)
            if includeGlobal {
                bundledGlobalCosmetic.append(contentsOf: set.global)
            }
            for (domain, selectors) in set.domains where !settings.isDomainDisabled(domain) {
                bundledDomainCosmetic[domain, default: []].append(contentsOf: selectors)
            }
        }

        if settings.blockAds {
            collectBundledNetwork("easylist")
            collectBundledNetwork("japan-ads")
            collectBundledCosmetic("easylist", includeGlobal: true)

            if !settings.isDomainDisabled("youtube.com") {
                let ytSelectors = youtubeCosmeticSelectors
                domainCosmeticSelectors["youtube.com", default: []].append(contentsOf: ytSelectors)
                let simpleYTSelectors = ytSelectors.filter(isWebKitContentBlockerCSSCompatible)
                if !simpleYTSelectors.isEmpty {
                    appendCSSHide(simpleYTSelectors.joined(separator: ", "), ifDomains: ["*youtube.com"])
                }
            }
        }

        if settings.blockTrackers {
            collectBundledNetwork("easyprivacy")
            collectBundledNetwork("japan-trackers")
            collectBundledCosmetic("easyprivacy", includeGlobal: true)
        }

        if settings.blockAnnoyances {
            collectBundledNetwork("annoyances")
            // Fanboy Annoyances ships ~27k generic global CSS selectors (mostly niche cookie/modal
            // class names). Injecting all 27k globally into every page adds heavy style-resolution
            // overhead on large SPAs; keep its 26k+ domain-scoped rules and network blocks instead.
            collectBundledCosmetic("annoyances", includeGlobal: false)
        }

        for item in parseCustomFilters(settings.customFilters) {
            switch item {
            case .globalCosmetic(let selector):
                cosmeticSelectors.append(selector)
            case .domainCosmetic(let domains, let selector):
                let activeDomains = domains.filter { d in
                    guard !settings.isDomainDisabled(d) else { return false }
                    let isYT = (d == "youtube.com" || d.hasSuffix(".youtube.com") || d == "youtu.be")
                    if isYT && selector.contains("#player-ads") {
                        return false
                    }
                    return true
                }
                guard !activeDomains.isEmpty else { continue }
                for d in activeDomains {
                    domainCosmeticSelectors[d, default: []].append(selector)
                }
                if isWebKitContentBlockerCSSCompatible(selector) {
                    appendCSSHide(selector, ifDomains: activeDomains.map { "*\($0)" })
                }
            case .networkBlock(let domainOrPath, let thirdPartyOnly):
                appendNetworkBlock(domainOrPath, thirdPartyOnly: thirdPartyOnly)
            }
        }

        // Bundled cosmetic selectors: the native-compatible ones become
        // css-display-none rules (globals in chunks with YouTube excluded,
        // for the same bait-element reason as the generic rules below;
        // domain-specific ones scoped with if-domain). The rest go to the
        // in-page cosmetic engine, which can express selectors that WebKit
        // content rules cannot (e.g. :has()).
        if !bundledGlobalCosmetic.isEmpty {
            let uniqueGlobals = deduplicatePreservingOrder(bundledGlobalCosmetic)
            let nativeGlobals = uniqueGlobals.filter(isWebKitContentBlockerCSSCompatible)
            let jsGlobals = uniqueGlobals.filter { !isWebKitContentBlockerCSSCompatible($0) }
            cosmeticSelectors.append(contentsOf: jsGlobals)
            let chunkSize = 500
            var index = 0
            while index < nativeGlobals.count {
                let chunk = nativeGlobals[index..<min(index + chunkSize, nativeGlobals.count)]
                appendCSSHide(chunk.joined(separator: ", "), extraUnlessDomains: globalCosmeticExemptDomains)
                index += chunkSize
            }
        }
        // Sorted by domain: dictionary iteration order varies between
        // builds, and the tail rules' order feeds the chunk JSON whose
        // content hash keys the compiled-list cache — the build must be
        // byte-for-byte deterministic for cache lookups to hit.
        for (domain, selectors) in bundledDomainCosmetic.sorted(by: { $0.key < $1.key }) {
            let unique = deduplicatePreservingOrder(selectors)
            let native = unique.filter(isWebKitContentBlockerCSSCompatible)
            let jsOnly = unique.filter { !isWebKitContentBlockerCSSCompatible($0) }
            if !native.isEmpty {
                appendCSSHide(native.joined(separator: ", "), ifDomains: ["*\(domain)"])
            }
            if !jsOnly.isEmpty {
                domainCosmeticSelectors[domain, default: []].append(contentsOf: jsOnly)
            }
        }

        if !cosmeticSelectors.isEmpty {
            let uniqueSelectors = deduplicatePreservingOrder(cosmeticSelectors)
            let nativeCompatible = uniqueSelectors.filter(isWebKitContentBlockerCSSCompatible)
            if !nativeCompatible.isEmpty {
                // Exclude YouTube from generic cosmetic selectors (.ad-container, .adsbygoogle, .ad-banner, etc.)
                // because YouTube injects hidden bait elements with those exact classes to detect ad blockers.
                appendCSSHide(nativeCompatible.joined(separator: ", "), extraUnlessDomains: ["*youtube.com", "*youtu.be"])
            }
            cosmeticSelectors = uniqueSelectors
        }

        func serialize(_ ruleSet: [[String: Any]]) -> String {
            // `.sortedKeys` canonicalizes dictionary key order so the
            // chunk JSON (and therefore its content hash) is identical
            // across launches, not just within one process.
            let data = (try? JSONSerialization.data(withJSONObject: ruleSet, options: [.sortedKeys])) ?? Data("[]".utf8)
            return String(data: data, encoding: .utf8) ?? "[]"
        }

        var chunkRuleSets = bundledChunks
        var tailIndex = 0
        while tailIndex < tailRules.count {
            chunkRuleSets.append(Array(tailRules[tailIndex..<min(tailIndex + maxRulesPerList, tailRules.count)]))
            tailIndex += maxRulesPerList
        }

        return CompiledAdBlockRules(
            contentRuleListJSONChunks: chunkRuleSets.map(serialize),
            cosmeticSelectors: cosmeticSelectors,
            domainCosmeticSelectors: domainCosmeticSelectors,
            ruleCount: bundledRuleCount + tailRules.count
        )
    }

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
            let candidateSelectors = globalSelectors.slice();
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
            function scheduleCountHidden() {
                if (document.hidden) return;
                setTimeout(countHiddenOnce, 600);
            }
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', () => {
                    ensureCosmeticStyle();
                    scheduleCountHidden();
                }, { once: true });
            } else {
                scheduleCountHidden();
            }
            window.addEventListener('load', () => {
                if (!document.hidden) {
                    setTimeout(countHiddenOnce, 1200);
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

    private struct CompiledRuleManifest: Codable {
        let settingsFingerprint: String
        let listIdentifiers: [String]
        let cosmeticSelectors: [String]
        let domainCosmeticSelectors: [String: [String]]
        let ruleCount: Int
    }

    internal static func defaultManifestCacheURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return caches
            .appendingPathComponent("dev.arch.browser", isDirectory: true)
            .appendingPathComponent("adblock-manifest-\(ruleListIdentifier).json")
    }

    internal static func settingsFingerprint(for settings: AdBlockSettings) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let settingsData = (try? encoder.encode(settings)) ?? Data()
        let payload = [
            ruleListIdentifier,
            String(decoding: settingsData, as: UTF8.self),
            excludedBundledNetworkURLFilterSubstrings.joined(separator: ","),
            globalCosmeticExemptDomains.joined(separator: ",")
        ].joined(separator: "|")
        return contentHash(of: payload)
    }

    private static func loadManifest(at url: URL, expectedFingerprint: String) -> CompiledRuleManifest? {
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(CompiledRuleManifest.self, from: data),
              manifest.settingsFingerprint == expectedFingerprint,
              !manifest.listIdentifiers.isEmpty else {
            return nil
        }
        return manifest
    }

    private static func saveManifest(_ manifest: CompiledRuleManifest, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(manifest) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Builds the rules and compiles them into WebKit content rule
    /// lists. The rule build (~145k bundled rules) runs in a detached
    /// task so it never blocks the caller's thread — on the launch path
    /// this runs on the main actor's behalf, where the synchronous build
    /// used to stall the first window for seconds.
    ///
    /// When `preferFastManifestCache` is true (used by `BrowserStore` on
    /// launch), a persisted manifest keyed by `settingsFingerprint` lets
    /// subsequent launches look up every pre-compiled `WKContentRuleList`
    /// directly without re-parsing and re-serializing 15 MB of bundled
    /// JSON. If any cached list is missing from WebKit's store, it falls
    /// back transparently to a full build and refreshes the manifest.
    public static func compileContentRuleLists(
        from settings: AdBlockSettings,
        preferFastManifestCache: Bool = false,
        manifestCacheURL: URL? = nil
    ) async -> ([WKContentRuleList], CompiledAdBlockRules) {
        guard settings.isEnabled else {
            return ([], .empty)
        }
        guard let store = await MainActor.run(body: { WKContentRuleListStore.default() }) else {
            let compiled = await Task.detached(priority: .userInitiated) {
                buildRules(from: settings)
            }.value
            return ([], compiled)
        }

        let resolvedManifestURL = manifestCacheURL ?? defaultManifestCacheURL()
        let fingerprint = settingsFingerprint(for: settings)

        if preferFastManifestCache,
           let manifest = await Task.detached(priority: .userInitiated, operation: {
               loadManifest(at: resolvedManifestURL, expectedFingerprint: fingerprint)
           }).value {
            if let fastLists = await lookUpAllCachedLists(store: store, identifiers: manifest.listIdentifiers) {
                let fastCompiled = CompiledAdBlockRules(
                    contentRuleListJSONChunks: [],
                    cosmeticSelectors: manifest.cosmeticSelectors,
                    domainCosmeticSelectors: manifest.domainCosmeticSelectors,
                    ruleCount: manifest.ruleCount
                )
                return (fastLists, fastCompiled)
            }
        }

        let compiled = await Task.detached(priority: .userInitiated) {
            buildRules(from: settings)
        }.value
        guard compiled.ruleCount > 0 else {
            return ([], compiled)
        }

        var lists: [WKContentRuleList] = []
        for (index, chunkJSON) in compiled.contentRuleListJSONChunks.enumerated() {
            let chunkLists = await compileChunk(
                store: store,
                json: chunkJSON,
                identifier: "\(ruleListIdentifier).\(index).\(contentHash(of: chunkJSON))"
            )
            lists.append(contentsOf: chunkLists)
        }

        if preferFastManifestCache && !lists.isEmpty {
            let identifiers: [String] = await MainActor.run {
                lists.compactMap(\.identifier)
            }
            if identifiers.count == lists.count {
                let manifest = CompiledRuleManifest(
                    settingsFingerprint: fingerprint,
                    listIdentifiers: identifiers,
                    cosmeticSelectors: compiled.cosmeticSelectors,
                    domainCosmeticSelectors: compiled.domainCosmeticSelectors,
                    ruleCount: compiled.ruleCount
                )
                Task.detached(priority: .utility) {
                    saveManifest(manifest, to: resolvedManifestURL)
                }
            }
        }
        return (lists, compiled)
    }

    @MainActor
    private static func lookUpAllCachedLists(
        store: WKContentRuleListStore,
        identifiers: [String]
    ) async -> [WKContentRuleList]? {
        var resolved: [WKContentRuleList] = []
        resolved.reserveCapacity(identifiers.count)
        for id in identifiers {
            let list: WKContentRuleList? = await withCheckedContinuation { continuation in
                store.lookUpContentRuleList(forIdentifier: id) { list, _ in
                    continuation.resume(returning: list)
                }
            }
            guard let list else { return nil }
            resolved.append(list)
        }
        return resolved
    }

    /// Stable short hash of a chunk's JSON, used to key the compiled
    /// list in the store: identical content reuses the cached list,
    /// different content can never collide with a stale entry.
    private static func contentHash(of json: String) -> String {
        let digest = SHA256.hash(data: Data(json.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// Resolves one chunk to a compiled list, preferring the store's
    /// cached list for the chunk's identifier. If WebKit rejects the
    /// chunk as a whole, the rule set is bisected and each half retried,
    /// so one oversized or offending region cannot take down the entire
    /// list; a single rule that still fails on its own is dropped. The
    /// store's API is main-actor isolated in the SDK; the calls here
    /// only hand JSON to WebKit and await its completion, so this never
    /// holds the main thread for the duration of a compile.
    @MainActor
    private static func compileChunk(
        store: WKContentRuleListStore,
        json: String,
        identifier: String
    ) async -> [WKContentRuleList] {
        let cached: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let cached {
            return [cached]
        }
        let list: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let list {
            return [list]
        }
        guard let data = json.data(using: .utf8),
              let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              rules.count > 1 else {
            return []
        }
        let mid = rules.count / 2
        var results: [WKContentRuleList] = []
        for (suffix, half) in [("a", Array(rules[..<mid])), ("b", Array(rules[mid...]))] {
            guard let halfData = try? JSONSerialization.data(withJSONObject: half, options: []),
                  let halfJSON = String(data: halfData, encoding: .utf8) else {
                continue
            }
            let halfLists = await compileChunk(
                store: store,
                json: halfJSON,
                identifier: "\(identifier).\(suffix)"
            )
            results.append(contentsOf: halfLists)
        }
        return results
    }

    // MARK: - Internal Shared Helpers

    internal static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    internal static func escapeForWebKitRegex(_ literal: String) -> String {
        let special = Set(".+*?^$()[]{}|\\")
        var result = ""
        result.reserveCapacity(literal.count * 2)
        for ch in literal {
            if special.contains(ch) {
                result.append("\\")
            }
            result.append(ch)
        }
        return result
    }

    internal static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }
}
