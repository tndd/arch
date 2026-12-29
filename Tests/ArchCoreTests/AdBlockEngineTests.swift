import Foundation
import Testing
@preconcurrency import WebKit
@testable import ArchCore

// 旧 ArchCheck §2 "AdBlock Rules & Custom Filters" と §3 "WKContentRuleList compilation" からの移行。
// 対応表:
//   "AdBlock builds >50 rules"                                   -> buildsBundledScaleRules()（Issue #1 で同梱リスト規模のしきい値へ更新）
//   "AdBlock parses global cosmetic filter"                      -> parsesGlobalCosmeticFilter()
//   "AdBlock parses domain cosmetic filter"                      -> parsesDomainCosmeticFilter()
//   "AdBlock parses ||domain^ custom rule"                       -> parsesDomainAnchorCustomRule()
//   "AdBlock encodes unless-domain whitelist"                    -> encodesUnlessDomainWhitelist()
//   "AdBlock whitelist check active"                             -> whitelistCheckActive()
//   "AdBlock whitelist check disabled (exact, www, subdomain)"   -> whitelistCheckDisabled()
//   "WebKit WKContentRuleListStore compiles rules without error" -> contentRuleListCompiles()
//   "AdBlock script includes YouTube json-prune & instant skip"  -> scriptIncludesYouTubePruneAndSkip()
//   "YouTube AdBlocker avoids idle 120ms polling and uses MutationObserver" -> avoidsIdlePolling()
//   "AdBlock avoids tripping YouTube anti-adblock network canaries"         -> avoidsNetworkCanaries()
//   "YouTube AdBlocker avoids #player-ads honeypot and includes uBO anti-stall hooks" -> avoidsHoneypot()
//   "YouTube AdBlocker collapses parent rich-item/section ad wrappers (Polymer + 2026 Wiz)" -> collapsesParentWrappers()
@Suite("AdBlockEngine")
struct AdBlockEngineTests {
    private func parsedRules(_ compiled: CompiledAdBlockRules) -> [[String: Any]] {
        let data = Data(compiled.contentRuleListJSON.utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    // 固定の15万件を毎回変換せず共有する。決定性のテストは独立して二度生成する。
    private static let sharedRules = AdBlockEngine.buildRules(from: Self.makeSettings())
    private func makeSettings() -> AdBlockSettings { Self.makeSettings() }
    private static func makeSettings() -> AdBlockSettings {
        var adSettings = AdBlockSettings()
        adSettings.disabledDomains = ["example.com"]
        adSettings.customFilters = """
        ! Comment line
        ||custom-ad.test^
        ##.custom-banner
        news.test##.promo-box
        """
        return adSettings
    }

    @Test("AdBlock builds bundled lists at full scale (>100000 rules)")
    func buildsBundledScaleRules() {
        // Issue #1: the lists are no longer hand-written in Swift. Building
        // with default settings must load the bundled conversions of
        // EasyList / EasyPrivacy / Fanboy Annoyances plus the Japanese
        // supplement, which puts the rule count in the six figures. A count
        // in the old hand-written range means the resources failed to load.
        let compiled = Self.sharedRules
        #expect(compiled.ruleCount > 100_000)
    }

    @Test("Bundled lists cover representative ad, tracker, and Japanese supplement domains")
    func bundledListsCoverRepresentativeDomains() {
        let compiled = Self.sharedRules
        let rules = parsedRules(compiled)
        let blockFilters = rules.compactMap { rule -> String? in
            guard let action = rule["action"] as? [String: Any],
                  action["type"] as? String == "block",
                  let trigger = rule["trigger"] as? [String: Any] else { return nil }
            return trigger["url-filter"] as? String
        }
        #expect(blockFilters.contains { $0.contains("doubleclick\\.net") })
        #expect(blockFilters.contains { $0.contains("google-analytics\\.com") })
        #expect(blockFilters.contains { $0.contains("microad\\.jp") })
    }

    @Test("AdBlock parses global cosmetic filter")
    func parsesGlobalCosmeticFilter() {
        let compiled = Self.sharedRules
        #expect(compiled.cosmeticSelectors.contains(".custom-banner"))
    }

    @Test("AdBlock parses domain cosmetic filter")
    func parsesDomainCosmeticFilter() {
        let compiled = Self.sharedRules
        #expect(compiled.domainCosmeticSelectors["news.test"]?.contains(".promo-box") == true)
    }

    @Test("AdBlock parses ||domain^ custom rule")
    func parsesDomainAnchorCustomRule() {
        let compiled = Self.sharedRules
        #expect(compiled.contentRuleListJSON.contains("custom-ad\\\\.test"))
    }

    @Test("No compiled trigger combines if-domain with unless-domain")
    func noTriggerCombinesIfAndUnlessDomain() {
        // WebKit rejects such triggers outright, and a single one fails
        // the whole list compilation. The bundled lists contain
        // if-domain rules, so layering the user's disabled domains into
        // them as unless-domain must never produce the combination.
        let compiled = Self.sharedRules
        let offenders = parsedRules(compiled).filter { rule in
            guard let trigger = rule["trigger"] as? [String: Any] else { return false }
            return trigger["if-domain"] != nil && trigger["unless-domain"] != nil
        }
        #expect(offenders.isEmpty)
    }

    @Test("AdBlock encodes unless-domain whitelist")
    func encodesUnlessDomainWhitelist() {
        let compiled = Self.sharedRules
        #expect(compiled.contentRuleListJSON.contains("*example.com"))
    }

    @Test("AdBlock whitelist check active")
    func whitelistCheckActive() {
        #expect(makeSettings().isActive(forHost: "other.com") == true)
    }

    @Test("AdBlock whitelist check disabled (exact, www, and subdomain)")
    func whitelistCheckDisabled() {
        let adSettings = makeSettings()
        #expect(adSettings.isActive(forHost: "example.com") == false
            && adSettings.isActive(forHost: "www.example.com") == false
            && adSettings.isActive(forHost: "sub.example.com") == false)
    }

    @Test("Combined rule JSON is derived from the chunks on demand")
    func combinedJSONDerivedFromChunks() {
        // The combined document is no longer serialized during the rule
        // build (that serialization cost seconds on the launch path);
        // it is merged from the chunks when read, so it must contain
        // exactly the chunks' rules, nothing more and nothing less.
        let compiled = Self.sharedRules
        let chunkRuleCount = compiled.contentRuleListJSONChunks.reduce(0) { sum, chunk in
            let data = Data(chunk.utf8)
            let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
            return sum + rules.count
        }
        #expect(chunkRuleCount > 0)
        #expect(parsedRules(compiled).count == chunkRuleCount)
    }

    @Test("Rule builds are byte-for-byte deterministic")
    func buildsAreDeterministic() {
        // Compiled lists are cached in the store under a hash of the
        // chunk JSON, so two builds from the same settings must produce
        // identical chunks — any nondeterminism (e.g. dictionary
        // iteration order leaking into rule order) silently defeats
        // the cache and recompiles everything on every launch.
        let first = AdBlockEngine.buildRules(from: makeSettings())
        let second = AdBlockEngine.buildRules(from: makeSettings())
        #expect(first.contentRuleListJSONChunks == second.contentRuleListJSONChunks)
        #expect(first.ruleCount == second.ruleCount)
    }

    @MainActor
    @Test(
        "Second compile of unchanged rules resolves the same store lists",
        .enabled(if: ProcessInfo.processInfo.environment["ARCH_SKIP_SLOW_TESTS"] != "1")
    )
    func compileReusesStoreCacheForUnchangedRules() async {
        // Each chunk is keyed in the store by a hash of its content, so
        // compiling the same settings twice must resolve the same list
        // identifiers (the second pass is served by lookUp instead of a
        // full recompile).
        let settings = makeSettings()
        let (firstLists, _) = await AdBlockEngine.compileContentRuleLists(from: settings)
        let (secondLists, _) = await AdBlockEngine.compileContentRuleLists(from: settings)
        #expect(!firstLists.isEmpty)
        #expect(firstLists.map(\.identifier) == secondLists.map(\.identifier))
    }

    @Test(
        "WebKit WKContentRuleListStore compiles rules without error",
        .enabled(if: ProcessInfo.processInfo.environment["ARCH_SKIP_SLOW_TESTS"] != "1")
    )
    func contentRuleListCompiles() async {
        // The bundled set is far beyond what WebKit accepts as a single
        // list, so compilation consumes the per-source chunks; every chunk
        // must compile as-is (no bisection fallback, no dropped rules).
        let (ruleLists, compiled) = await AdBlockEngine.compileContentRuleLists(from: makeSettings())
        #expect(!ruleLists.isEmpty)
        #expect(ruleLists.count == compiled.contentRuleListJSONChunks.count)
    }

    @Test("AdBlock script includes YouTube json-prune & instant skip")
    func scriptIncludesYouTubePruneAndSkip() {
        let adSettings = makeSettings()
        let compiled = Self.sharedRules
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(ytScript.contains("adPlacements") && ytScript.contains("ytp-skip-ad-button"))
    }

    @Test("General cosmetic script avoids continuous body subtree MutationObserver sweeps on SPAs")
    func generalCosmeticAvoidsContinuousSubtreeSweeps() {
        let adSettings = makeSettings()
        let compiled = Self.sharedRules
        let clientScript = AdBlockEngine.generalCosmeticClientScriptSource(
            settings: adSettings,
            compiled: compiled,
            eventChannel: "__test_ch"
        )
        #expect(!clientScript.contains("subtree: true"))
        #expect(clientScript.contains("CSS.supports"))
        #expect(clientScript.contains("chatgpt.com"))
        #expect(clientScript.contains("gemini.google.com"))
        #expect(clientScript.contains("exempt ?") && clientScript.contains(".custom-banner"))
        #expect(clientScript.contains("subtree: false"))
    }

    @Test("YouTube AdBlocker avoids idle 120ms polling and uses MutationObserver")
    func avoidsIdlePolling() {
        let adSettings = makeSettings()
        let compiled = Self.sharedRules
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(!ytScript.contains("setInterval(handleYouTubePlayerAd, 120)")
            && ytScript.contains("MutationObserver")
            && ytScript.contains("visibilitychange")
            && ytScript.contains("isPlaybackRoute")
            && !ytScript.contains("new Proxy(origArrPush")
            && !ytScript.contains("new Proxy(origMapHas"))
    }

    @Test("AdBlock avoids tripping YouTube anti-adblock network canaries")
    func avoidsNetworkCanaries() {
        let compiled = Self.sharedRules
        // The canary guard is scoped to youtube.com itself. The old
        // hand-written lists avoided the strings "log_event" / "ctier"
        // anywhere; the bundled EasyPrivacy conversion legitimately blocks
        // log_event endpoints on sibling hosts (youtube-nocookie.com,
        // youtube.googleapis.com, youtubekids.com), which is standard list
        // behaviour. What must never be blocked are youtube.com's own
        // canary patterns, whose success YouTube uses as an ad-block
        // detection signal.
        let canaryBlocks = parsedRules(compiled).filter { rule in
            guard let trigger = rule["trigger"] as? [String: Any],
                  let filter = trigger["url-filter"] as? String,
                  let action = rule["action"] as? [String: Any],
                  action["type"] as? String == "block" else { return false }
            return filter.contains("youtube\\.com")
                && (filter.contains("log_event") || filter.contains("ctier"))
        }
        #expect(canaryBlocks.isEmpty)
        #expect(compiled.contentRuleListJSON.contains("*youtube.com"))
    }

    @Test("YouTube AdBlocker avoids #player-ads honeypot and includes uBO anti-stall hooks")
    func avoidsHoneypot() {
        let adSettings = makeSettings()
        let compiled = Self.sharedRules
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(!compiled.contentRuleListJSON.contains("#player-ads") && ytScript.contains("onAbnormalityDetected") && ytScript.contains("onSnackbarMessage") && ytScript.contains("get_watch"))
    }

    @Test("YouTube AdBlocker collapses parent rich-item/section ad wrappers (Polymer + 2026 Wiz)")
    func collapsesParentWrappers() {
        let adSettings = makeSettings()
        let compiled = Self.sharedRules
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(ytScript.contains("ytwAdSlotRendererHost") && ytScript.contains("ytdRichItemRendererHighlightBorder") && ytScript.contains("ytd-rich-section-renderer:not(:has(ytd-rich-shelf-renderer))"))
    }

    @Test("AdBlock excludes Muse auth event endpoint and exempts heavy SPAs from global CSS injection")
    func excludesMuseAuthAndExemptsHeavySPAsFromGlobalCSS() {
        let compiled = AdBlockEngine.buildRules(from: AdBlockSettings())
        let rules = parsedRules(compiled)

        let museAuthBlocks = rules.filter { rule in
            guard let trigger = rule["trigger"] as? [String: Any],
                  let filter = trigger["url-filter"] as? String else { return false }
            return filter.contains("muse\\.ai/api/auth/caa-events")
        }
        #expect(museAuthBlocks.isEmpty)

        // Gemini の同一オリジン疎通確認 (/generate_204?) が誤遮断されないこと (#110)
        let gemini204Blocks = rules.filter { rule in
            guard let trigger = rule["trigger"] as? [String: Any],
                  let filter = trigger["url-filter"] as? String,
                  filter == "/generate_204\\?" else { return false }
            let unless = trigger["unless-domain"] as? [String] ?? []
            return !unless.contains("*gemini.google.com")
        }
        #expect(gemini204Blocks.isEmpty)

        let globalCSSRules = rules.filter { rule in
            guard let action = rule["action"] as? [String: Any],
                  action["type"] as? String == "css-display-none",
                  let trigger = rule["trigger"] as? [String: Any] else { return false }
            return trigger["if-domain"] == nil
        }
        #expect(!globalCSSRules.isEmpty)
        // Fanboy Annoyances' ~27k generic global CSS selectors are omitted (leaving ~28 chunks of 500)
        #expect(globalCSSRules.count <= 35)
        for rule in globalCSSRules {
            let unless = (rule["trigger"] as? [String: Any])?["unless-domain"] as? [String] ?? []
            #expect(unless.contains("*gemini.google.com"))
            #expect(unless.contains("*muse.ai"))
            #expect(unless.contains("*youtube.com"))
        }
    }

    @MainActor
    @Test(
        "Fast manifest cache reuses compiled WKContentRuleList identifiers without rebuilding JSON",
        .enabled(if: ProcessInfo.processInfo.environment["ARCH_SKIP_SLOW_TESTS"] != "1")
    )
    func fastManifestCacheReusesCompiledLists() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-adblock-manifest-\(UUID().uuidString)", isDirectory: true)
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settings = makeSettings()
        let (firstLists, firstCompiled) = await AdBlockEngine.compileContentRuleLists(
            from: settings,
            preferFastManifestCache: true,
            manifestCacheURL: manifestURL
        )
        // Wait briefly for utility manifest save
        let deadline = Date().addingTimeInterval(2.0)
        while !FileManager.default.fileExists(atPath: manifestURL.path) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(FileManager.default.fileExists(atPath: manifestURL.path))

        let (secondLists, secondCompiled) = await AdBlockEngine.compileContentRuleLists(
            from: settings,
            preferFastManifestCache: true,
            manifestCacheURL: manifestURL
        )
        #expect(!firstLists.isEmpty)
        #expect(firstLists.map(\.identifier) == secondLists.map(\.identifier))
        #expect(secondCompiled.ruleCount == firstCompiled.ruleCount)
        #expect(secondCompiled.contentRuleListJSONChunks.isEmpty)
    }

    @MainActor
    @Test("Stale compiled AdBlock rule lists are pruned while keeping active and unrelated lists (#129)")
    func prunesStaleCompiledRuleListsSafely() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-rule-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try #require(WKContentRuleListStore(url: tempDir))
        let minimalJSON = #"[{"trigger":{"url-filter":"example\\.invalid"},"action":{"type":"block"}}]"#

        func compileDummy(_ id: String) async throws {
            let compiled: WKContentRuleList? = await withCheckedContinuation { continuation in
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: minimalJSON) { list, _ in
                    continuation.resume(returning: list)
                }
            }
            try #require(compiled != nil)
        }

        let keepID = "\(AdBlockEngine.ruleListIdentifier).0.activehash"
        let staleOldVersionID = "dev.arch.adblocker.rules.v7.0.oldhash"
        let staleSameVersionID = "\(AdBlockEngine.ruleListIdentifier).0.stalehash"
        let unrelatedID = "com.example.other.rules.v1"

        try await compileDummy(keepID)
        try await compileDummy(staleOldVersionID)
        try await compileDummy(staleSameVersionID)
        try await compileDummy(unrelatedID)

        let removed = await AdBlockEngine.pruneStaleCompiledRuleLists(
            in: store,
            keepingIdentifiers: [keepID]
        )
        #expect(removed == 2)

        let remaining: [String] = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { ids in
                continuation.resume(returning: ids ?? [])
            }
        }
        #expect(Set(remaining) == Set([keepID, unrelatedID]))
    }
}
