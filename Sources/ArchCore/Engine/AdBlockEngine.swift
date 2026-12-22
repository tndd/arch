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
    public static let ruleListIdentifier = "dev.arch.adblocker.rules.v7"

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

        func collectBundledCosmetic(_ name: String) {
            let set = BundledAdBlockLists.cosmetic(name)
            bundledGlobalCosmetic.append(contentsOf: set.global)
            for (domain, selectors) in set.domains where !settings.isDomainDisabled(domain) {
                bundledDomainCosmetic[domain, default: []].append(contentsOf: selectors)
            }
        }

        if settings.blockAds {
            collectBundledNetwork("easylist")
            collectBundledNetwork("japan-ads")
            collectBundledCosmetic("easylist")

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
            collectBundledCosmetic("easyprivacy")
        }

        if settings.blockAnnoyances {
            collectBundledNetwork("annoyances")
            collectBundledCosmetic("annoyances")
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
                appendCSSHide(chunk.joined(separator: ", "), extraUnlessDomains: ["*youtube.com", "*youtu.be"])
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
            for (const [domain, sels] of Object.entries(domainMap)) {
                if (host === domain || host.endsWith('.' + domain)) {
                    candidateSelectors = candidateSelectors.concat(sels);
                }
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
                if (document.hidden) return;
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
                document.addEventListener('DOMContentLoaded', () => {
                    ensureCosmeticStyle();
                    setTimeout(countHiddenOnce, 400);
                }, { once: true });
            } else {
                setTimeout(countHiddenOnce, 400);
            }
            window.addEventListener('load', () => {
                setTimeout(countHiddenOnce, 1200);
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

    /// Builds the rules and compiles them into WebKit content rule
    /// lists. The rule build (~150k bundled rules) runs in a detached
    /// task so it never blocks the caller's thread — on the launch path
    /// this runs on the main actor's behalf, where the synchronous build
    /// used to stall the first window for seconds. Compilation itself is
    /// asynchronous, and each chunk is first looked up in the store
    /// under a content-derived identifier, so an unchanged chunk reuses
    /// the previously compiled list instead of recompiling on every
    /// launch; a changed chunk hashes to a new identifier and compiles
    /// fresh.
    public static func compileContentRuleLists(from settings: AdBlockSettings) async -> ([WKContentRuleList], CompiledAdBlockRules) {
        let compiled = await Task.detached(priority: .userInitiated) {
            buildRules(from: settings)
        }.value
        guard settings.isEnabled, compiled.ruleCount > 0,
              let store = await MainActor.run(body: { WKContentRuleListStore.default() }) else {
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
        return (lists, compiled)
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
