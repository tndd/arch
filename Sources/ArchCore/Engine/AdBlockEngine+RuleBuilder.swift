import Foundation

extension AdBlockEngine {
    /// 設定と同梱リストから WebKit 向けの規則を組み立てる。
    /// 出力は同じ設定なら常に同じになる。内容のハッシュがコンパイル済みキャッシュの鍵になるため。
    internal struct RuleBuilder {
        private let settings: AdBlockSettings
        private let unlessDomains: [String]
        private let maxRulesPerList = 40_000

        // Only the total count of bundled rules is tracked; the combined rule array is never materialized.
        private var bundledRuleCount = 0
        private var tailRules: [[String: Any]] = []
        private var bundledChunks: [[[String: Any]]] = []
        private var cosmeticSelectors: [String] = []
        private var domainCosmeticSelectors: [String: [String]] = [:]
        private var bundledGlobalCosmetic: [String] = []
        private var bundledDomainCosmetic: [String: [String]] = [:]

        init(settings: AdBlockSettings) {
            self.settings = settings
            unlessDomains = settings.normalizedDisabledDomains.map { "*\($0)" }
        }

        mutating func build() -> CompiledAdBlockRules {
            addBundledLists()
            addCustomFilters()
            addBundledGlobalCosmetics()
            addBundledDomainCosmetics()
            addRemainingCosmetics()
            return assemble()
        }

        // MARK: - 規則の追加

        private func makeURLFilter(for domainOrPath: String) -> String {
            let escaped = AdBlockEngine.escapeForWebKitRegex(domainOrPath)
            if domainOrPath.contains("/") {
                return "^https?://([^/]+\\.)?\(escaped)"
            }
            return "^https?://([^/]+\\.)?\(escaped)[:/]"
        }

        private mutating func appendNetworkBlock(_ domainOrPath: String, thirdPartyOnly: Bool) {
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

        private mutating func appendCSSHide(_ selector: String, ifDomains: [String]? = nil, extraUnlessDomains: [String] = []) {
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

        /// Bundled converted lists are emitted as per-source segments:
        /// within a segment every exception lands after the blocks it can
        /// cancel (WebKit's ignore-previous-rules only cancels rules above
        /// it in the same list). For chunking, a segment becomes chunks of
        /// at most `maxRulesPerList` block rules, each chunk followed by
        /// the source's full exception set so the cancellation works in
        /// every chunk. The user's disabled domains are layered into each
        /// bundled rule's unless-domain here; custom filters are appended
        /// afterwards as tail rules.
        private mutating func emitBundledSegment(blocks: [[String: Any]], exceptions: [[String: Any]]) {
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

        private mutating func collectBundledNetwork(_ name: String) {
            var blocks: [[String: Any]] = []
            var exceptions: [[String: Any]] = []
            for original in BundledAdBlockLists.networkRules(name) {
                var rule = original
                if var trigger = rule["trigger"] as? [String: Any],
                   let urlFilter = trigger["url-filter"] as? String {
                    if AdBlockEngine.excludedBundledNetworkURLFilterSubstrings.contains(where: { urlFilter.contains($0) }) {
                        continue
                    }
                    if trigger["if-domain"] == nil,
                       let extraExemptions = AdBlockEngine.bundledNetworkRuleUnlessDomainOverrides[urlFilter],
                       !extraExemptions.isEmpty {
                        var excluded = trigger["unless-domain"] as? [String] ?? []
                        for d in extraExemptions where !excluded.contains(d) {
                            excluded.append(d)
                        }
                        trigger["unless-domain"] = excluded
                        rule["trigger"] = trigger
                    }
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

        private mutating func collectBundledCosmetic(_ name: String, includeGlobal: Bool = true) {
            let set = BundledAdBlockLists.cosmetic(name)
            if includeGlobal {
                bundledGlobalCosmetic.append(contentsOf: set.global)
            }
            for (domain, selectors) in set.domains where !settings.isDomainDisabled(domain) {
                bundledDomainCosmetic[domain, default: []].append(contentsOf: selectors)
            }
        }

        // MARK: - 組み立ての段階

        private mutating func addBundledLists() {
            if settings.blockAds {
                collectBundledNetwork("easylist")
                collectBundledNetwork("japan-ads")
                collectBundledCosmetic("easylist", includeGlobal: true)

                if !settings.isDomainDisabled("google.com") {
                    appendCSSHide(AdBlockEngine.googleSponsoredSelector, ifDomains: ["*google.com", "*google.co.jp"])
                }

                if !settings.isDomainDisabled("youtube.com") {
                    let ytSelectors = AdBlockEngine.youtubeCosmeticSelectors
                    domainCosmeticSelectors["youtube.com", default: []].append(contentsOf: ytSelectors)
                    let simpleYTSelectors = ytSelectors.filter(AdBlockEngine.isWebKitContentBlockerCSSCompatible)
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
        }

        private mutating func addCustomFilters() {
            for item in AdBlockEngine.parseCustomFilters(settings.customFilters) {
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
                    if AdBlockEngine.isWebKitContentBlockerCSSCompatible(selector) {
                        appendCSSHide(selector, ifDomains: activeDomains.map { "*\($0)" })
                    }
                case .networkBlock(let domainOrPath, let thirdPartyOnly):
                    appendNetworkBlock(domainOrPath, thirdPartyOnly: thirdPartyOnly)
                }
            }
        }

        private mutating func addBundledGlobalCosmetics() {
            // Bundled cosmetic selectors: the native-compatible ones become
            // css-display-none rules (globals in chunks with YouTube excluded,
            // for the same bait-element reason as the generic rules below;
            // domain-specific ones scoped with if-domain). The rest go to the
            // in-page cosmetic engine, which can express selectors that WebKit
            // content rules cannot (e.g. :has()).
            if !bundledGlobalCosmetic.isEmpty {
                let uniqueGlobals = AdBlockEngine.deduplicatePreservingOrder(bundledGlobalCosmetic)
                let nativeGlobals = uniqueGlobals.filter(AdBlockEngine.isWebKitContentBlockerCSSCompatible)
                let jsGlobals = uniqueGlobals.filter { !AdBlockEngine.isWebKitContentBlockerCSSCompatible($0) }
                cosmeticSelectors.append(contentsOf: jsGlobals)
                let chunkSize = 500
                var index = 0
                while index < nativeGlobals.count {
                    let chunk = nativeGlobals[index..<min(index + chunkSize, nativeGlobals.count)]
                    appendCSSHide(chunk.joined(separator: ", "), extraUnlessDomains: AdBlockEngine.globalCosmeticExemptDomains)
                    index += chunkSize
                }
            }
        }

        private mutating func addBundledDomainCosmetics() {
            // Sorted by domain: dictionary iteration order varies between
            // builds, and the tail rules' order feeds the chunk JSON whose
            // content hash keys the compiled-list cache — the build must be
            // byte-for-byte deterministic for cache lookups to hit.
            for (domain, selectors) in bundledDomainCosmetic.sorted(by: { $0.key < $1.key }) {
                let unique = AdBlockEngine.deduplicatePreservingOrder(selectors)
                let native = unique.filter(AdBlockEngine.isWebKitContentBlockerCSSCompatible)
                let jsOnly = unique.filter { !AdBlockEngine.isWebKitContentBlockerCSSCompatible($0) }
                if !native.isEmpty {
                    appendCSSHide(native.joined(separator: ", "), ifDomains: ["*\(domain)"])
                }
                if !jsOnly.isEmpty {
                    domainCosmeticSelectors[domain, default: []].append(contentsOf: jsOnly)
                }
            }
        }

        private mutating func addRemainingCosmetics() {
            if !cosmeticSelectors.isEmpty {
                let uniqueSelectors = AdBlockEngine.deduplicatePreservingOrder(cosmeticSelectors)
                let nativeCompatible = uniqueSelectors.filter(AdBlockEngine.isWebKitContentBlockerCSSCompatible)
                if !nativeCompatible.isEmpty {
                    // Exclude YouTube from generic cosmetic selectors (.ad-container, .adsbygoogle, .ad-banner, etc.)
                    // because YouTube injects hidden bait elements with those exact classes to detect ad blockers.
                    appendCSSHide(nativeCompatible.joined(separator: ", "), extraUnlessDomains: ["*youtube.com", "*youtu.be"])
                }
                cosmeticSelectors = uniqueSelectors
            }
        }

        private func serialize(_ ruleSet: [[String: Any]]) -> String {
            // `.sortedKeys` canonicalizes dictionary key order so the
            // chunk JSON (and therefore its content hash) is identical
            // across launches, not just within one process.
            let data = (try? JSONSerialization.data(withJSONObject: ruleSet, options: [.sortedKeys])) ?? Data("[]".utf8)
            return String(data: data, encoding: .utf8) ?? "[]"
        }

        private func assemble() -> CompiledAdBlockRules {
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
    }
}
