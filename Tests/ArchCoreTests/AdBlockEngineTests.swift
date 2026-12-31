import Foundation
import Testing
@preconcurrency import WebKit
@testable import ArchCore

// AdBlock テストを 3 層に分離:
//   1. AdBlockEngineTests (Pure・並列・超高速):
//      同梱 15 万件をロードせず、カスタムフィルタ・ホワイトリスト・スクリプト生成・決定性を検証。
//   2. AdBlockRuleStoreTests (Integration・直列・軽量):
//      一時ディレクトリ上の WKContentRuleListStore を用いた古いキャッシュ削除を検証。
//   3. AdBlockBundledRulesTests (Heavy・直列・ARCH_SKIP_SLOW_TESTS=1 でスキップ):
//      同梱 15 万件リストの規模・決定性・除外ルール・WKContentRuleList 実コンパイルを検証。

@Suite("AdBlockEngine")
struct AdBlockEngineTests {
    private static func parsedRules(_ compiled: CompiledAdBlockRules) -> [[String: Any]] {
        let data = Data(compiled.contentRuleListJSON.utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    /// 同梱リストをすべてオフにした軽量設定。Pure テストで 15 万件のパース・シリアライズを避ける。
    private static func makeLightSettings() -> AdBlockSettings {
        var adSettings = AdBlockSettings(
            isEnabled: true,
            blockAds: false,
            blockTrackers: false,
            blockAnnoyances: false
        )
        adSettings.disabledDomains = ["example.com", "paused.example"]
        adSettings.customFilters = """
        ! Comment line
        ||custom-ad.test^
        ||ads.tracker.test^$third-party
        ##.custom-banner
        news.test##.promo-box
        paused.example##.should-not-compile
        youtube.com###player-ads
        """
        return adSettings
    }

    private static let lightRules = AdBlockEngine.buildRules(from: Self.makeLightSettings())

    private static func makeYouTubeScriptSettings() -> AdBlockSettings {
        var adSettings = makeLightSettings()
        adSettings.blockAds = true
        return adSettings
    }

    @Test("Google 検索のスポンサー枠を隠すルールを広告ブロック時に含める (#176)")
    func hidesGoogleSponsoredResults() {
        let rules = AdBlockEngine.buildRules(from: AdBlockSettings(blockAds: true, blockTrackers: false, blockAnnoyances: false))
        #expect(rules.contentRuleListJSON.contains("#tads"))
        let off = AdBlockEngine.buildRules(from: AdBlockSettings(
            blockAds: true, blockTrackers: false, blockAnnoyances: false, disabledDomains: ["google.com"]))
        #expect(!off.contentRuleListJSON.contains("#tads"))
    }

    @Test("AdBlock parses global cosmetic filter")
    func parsesGlobalCosmeticFilter() {
        let compiled = Self.lightRules
        #expect(compiled.cosmeticSelectors.contains(".custom-banner"))
    }

    @Test("AdBlock parses domain cosmetic filter")
    func parsesDomainCosmeticFilter() {
        let compiled = Self.lightRules
        #expect(compiled.domainCosmeticSelectors["news.test"]?.contains(".promo-box") == true)
    }

    @Test("AdBlock parses ||domain^ custom rule and strips modifiers")
    func parsesDomainAnchorCustomRule() {
        let compiled = Self.lightRules
        #expect(compiled.contentRuleListJSON.contains("custom-ad\\\\.test"))
        #expect(compiled.contentRuleListJSON.contains("ads\\\\.tracker\\\\.test"))
    }

    @Test("Custom filters suppress disabled domains and YouTube #player-ads honeypot")
    func customFiltersSuppressDisabledDomainAndHoneypot() {
        let compiled = Self.lightRules
        #expect(compiled.domainCosmeticSelectors["paused.example"] == nil)
        #expect(!compiled.contentRuleListJSON.contains("should-not-compile"))
        #expect(!compiled.contentRuleListJSON.contains("#player-ads"))
        #expect(compiled.domainCosmeticSelectors["youtube.com"]?.contains("#player-ads") != true)
    }

    @Test("AdBlock encodes unless-domain whitelist")
    func encodesUnlessDomainWhitelist() {
        let compiled = Self.lightRules
        #expect(compiled.contentRuleListJSON.contains("*example.com"))
    }

    @Test("AdBlock whitelist check active")
    func whitelistCheckActive() {
        #expect(Self.makeLightSettings().isActive(forHost: "other.com") == true)
    }

    @Test("AdBlock whitelist check disabled (exact, www, and subdomain)")
    func whitelistCheckDisabled() {
        let adSettings = Self.makeLightSettings()
        #expect(adSettings.isActive(forHost: "example.com") == false
            && adSettings.isActive(forHost: "www.example.com") == false
            && adSettings.isActive(forHost: "sub.example.com") == false)
    }

    @Test("Combined rule JSON is derived from the chunks on demand")
    func combinedJSONDerivedFromChunks() {
        let compiled = Self.lightRules
        let chunkRuleCount = compiled.contentRuleListJSONChunks.reduce(0) { sum, chunk in
            let data = Data(chunk.utf8)
            let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
            return sum + rules.count
        }
        #expect(chunkRuleCount > 0)
        #expect(Self.parsedRules(compiled).count == chunkRuleCount)
    }

    @Test("Custom rule builds are byte-for-byte deterministic")
    func buildsCustomRulesDeterministically() {
        let second = AdBlockEngine.buildRules(from: Self.makeLightSettings())
        #expect(Self.lightRules.contentRuleListJSONChunks == second.contentRuleListJSONChunks)
        #expect(Self.lightRules.ruleCount == second.ruleCount)
    }

    @Test("AdBlock script includes YouTube json-prune & instant skip")
    func scriptIncludesYouTubePruneAndSkip() {
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(
            settings: Self.makeYouTubeScriptSettings(),
            compiled: Self.lightRules
        )
        #expect(ytScript.contains("adPlacements") && ytScript.contains("ytp-skip-ad-button"))
    }

    @Test("General cosmetic script avoids continuous body subtree MutationObserver sweeps on SPAs")
    func generalCosmeticAvoidsContinuousSubtreeSweeps() {
        let clientScript = AdBlockEngine.generalCosmeticClientScriptSource(
            settings: Self.makeLightSettings(),
            compiled: Self.lightRules,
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
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(
            settings: Self.makeYouTubeScriptSettings(),
            compiled: Self.lightRules
        )
        #expect(!ytScript.contains("setInterval(handleYouTubePlayerAd, 120)")
            && ytScript.contains("MutationObserver")
            && ytScript.contains("visibilitychange")
            && ytScript.contains("isPlaybackRoute")
            && !ytScript.contains("new Proxy(origArrPush")
            && !ytScript.contains("new Proxy(origMapHas"))
    }

    @Test("YouTube AdBlocker avoids #player-ads honeypot and includes uBO anti-stall hooks")
    func avoidsHoneypot() {
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(
            settings: Self.makeYouTubeScriptSettings(),
            compiled: Self.lightRules
        )
        #expect(!Self.lightRules.contentRuleListJSON.contains("#player-ads")
            && ytScript.contains("onAbnormalityDetected")
            && ytScript.contains("onSnackbarMessage")
            && ytScript.contains("get_watch"))
    }

    @Test("YouTube AdBlocker collapses parent rich-item/section ad wrappers (Polymer + 2026 Wiz)")
    func collapsesParentWrappers() {
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(
            settings: Self.makeYouTubeScriptSettings(),
            compiled: Self.lightRules
        )
        #expect(ytScript.contains("ytwAdSlotRendererHost")
            && ytScript.contains("ytdRichItemRendererHighlightBorder")
            && ytScript.contains("ytd-rich-section-renderer:not(:has(ytd-rich-shelf-renderer))"))
    }
}

@Suite("AdBlockRuleStore", .serialized)
struct AdBlockRuleStoreTests {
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

@Suite(
    "AdBlockBundledRules",
    .serialized,
    .enabled(if: TestTiers.isHeavyEnabled)
)
struct AdBlockBundledRulesTests {
    private static func makeBundledSettings() -> AdBlockSettings {
        var adSettings = AdBlockSettings()
        adSettings.disabledDomains = ["example.com"]
        return adSettings
    }

    private struct ParsedRule: Sendable {
        let actionType: String?
        let urlFilter: String?
        let ifDomain: [String]?
        let unlessDomain: [String]?
    }

    // 同梱 15 万件ルールのビルド・JSON 展開はスイート内で 1 回だけ行い再利用する。
    private static let sharedBundledRules = AdBlockEngine.buildRules(from: Self.makeBundledSettings())
    private static let sharedParsedRules: [ParsedRule] = {
        let data = Data(sharedBundledRules.contentRuleListJSON.utf8)
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return raw.map { rule in
            let action = rule["action"] as? [String: Any]
            let trigger = rule["trigger"] as? [String: Any]
            return ParsedRule(
                actionType: action?["type"] as? String,
                urlFilter: trigger?["url-filter"] as? String,
                ifDomain: trigger?["if-domain"] as? [String],
                unlessDomain: trigger?["unless-domain"] as? [String]
            )
        }
    }()

    @Test("AdBlock builds bundled lists at full scale (>100000 rules)")
    func buildsBundledScaleRules() {
        #expect(Self.sharedBundledRules.ruleCount > 100_000)
    }

    @Test("Bundled lists cover representative ad, tracker, and Japanese supplement domains")
    func bundledListsCoverRepresentativeDomains() {
        let blockFilters = Self.sharedParsedRules.compactMap { rule -> String? in
            guard rule.actionType == "block" else { return nil }
            return rule.urlFilter
        }
        #expect(blockFilters.contains { $0.contains("doubleclick\\.net") })
        #expect(blockFilters.contains { $0.contains("google-analytics\\.com") })
        #expect(blockFilters.contains { $0.contains("microad\\.jp") })
    }

    @Test("No bundled trigger combines if-domain with unless-domain")
    func noTriggerCombinesIfAndUnlessDomain() {
        let offenders = Self.sharedParsedRules.filter { rule in
            rule.ifDomain != nil && rule.unlessDomain != nil
        }
        #expect(offenders.isEmpty)
    }

    @Test("AdBlock avoids tripping YouTube anti-adblock network canaries and #player-ads honeypot")
    func avoidsNetworkCanariesAndHoneypot() {
        let canaryBlocks = Self.sharedParsedRules.filter { rule in
            guard rule.actionType == "block",
                  let filter = rule.urlFilter else { return false }
            return filter.contains("youtube\\.com")
                && (filter.contains("log_event") || filter.contains("ctier"))
        }
        #expect(canaryBlocks.isEmpty)
        let combinedJSON = Self.sharedBundledRules.contentRuleListJSON
        #expect(combinedJSON.contains("*youtube.com"))
        #expect(!combinedJSON.contains("#player-ads"))
    }

    @Test("AdBlock excludes Muse auth event endpoint, Gemini 204, and exempts heavy SPAs from global CSS injection")
    func excludesMuseAuthAndExemptsHeavySPAsFromGlobalCSS() {
        let rules = Self.sharedParsedRules

        let museAuthBlocks = rules.filter { rule in
            rule.urlFilter?.contains("muse\\.ai/api/auth/caa-events") == true
        }
        #expect(museAuthBlocks.isEmpty)

        // Gemini の同一オリジン疎通確認 (/generate_204?) が誤遮断されないこと (#110)
        let gemini204Blocks = rules.filter { rule in
            guard rule.urlFilter == "/generate_204\\?" else { return false }
            let unless = rule.unlessDomain ?? []
            return !unless.contains("*gemini.google.com")
        }
        #expect(gemini204Blocks.isEmpty)

        let globalCSSRules = rules.filter { rule in
            rule.actionType == "css-display-none" && rule.ifDomain == nil
        }
        #expect(!globalCSSRules.isEmpty)
        // Fanboy Annoyances' ~27k generic global CSS selectors are omitted (leaving ~28 chunks of 500)
        #expect(globalCSSRules.count <= 35)
        for rule in globalCSSRules {
            let unless = rule.unlessDomain ?? []
            #expect(unless.contains("*gemini.google.com"))
            #expect(unless.contains("*muse.ai"))
            #expect(unless.contains("*youtube.com"))
        }
    }

    @Test("Bundled rule builds are byte-for-byte deterministic")
    func buildsAreDeterministic() {
        // sharedBundledRules と再ビルド 1 回を比較し、不要な 2 重ビルドを避ける。
        let rebuilt = AdBlockEngine.buildRules(from: Self.makeBundledSettings())
        #expect(Self.sharedBundledRules.contentRuleListJSONChunks == rebuilt.contentRuleListJSONChunks)
        #expect(Self.sharedBundledRules.ruleCount == rebuilt.ruleCount)
    }

    @MainActor
    @Test("WebKit WKContentRuleListStore compiles all chunks without error and reuses cached lists")
    func contentRuleListCompilesAndReusesStoreCache() async {
        let settings = Self.makeBundledSettings()
        let (firstLists, compiled) = await AdBlockEngine.compileContentRuleLists(from: settings)
        #expect(!firstLists.isEmpty)
        #expect(firstLists.count == compiled.contentRuleListJSONChunks.count)

        let (secondLists, _) = await AdBlockEngine.compileContentRuleLists(from: settings)
        #expect(firstLists.map(\.identifier) == secondLists.map(\.identifier))
    }

    @MainActor
    @Test("Fast manifest cache reuses compiled WKContentRuleList identifiers without rebuilding JSON")
    func fastManifestCacheReusesCompiledLists() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-adblock-manifest-\(UUID().uuidString)", isDirectory: true)
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settings = Self.makeBundledSettings()
        let (firstLists, firstCompiled) = await AdBlockEngine.compileContentRuleLists(
            from: settings,
            preferFastManifestCache: true,
            manifestCacheURL: manifestURL
        )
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

    @Test("ビルドの内容が変わると起動時キャッシュの判定キーが変わる (#181)")
    func fingerprintFollowsBuildContents() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-stamp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("a".utf8).write(to: file)
        let before = AdBlockEngine.buildStamp(for: [file])
        try Data("ab".utf8).write(to: file)
        let after = AdBlockEngine.buildStamp(for: [file])
        let settings = AdBlockSettings()
        #expect(before != after)
        #expect(AdBlockEngine.settingsFingerprint(for: settings, buildStamp: before)
            != AdBlockEngine.settingsFingerprint(for: settings, buildStamp: after))
        #expect(BundledAdBlockLists.resourceURLs().contains { $0.lastPathComponent == "easylist-webkit.json" })
    }

    @Test("末尾の区切りは長いパスやホストに一致しない (#176)")
    func bundledRulesDoNotBlockGoogleLogos() throws {
        let logo = "https://www.google.com/logos/doodles/2027/new-years-day-s2x.png"
        let rules = ["easylist", "easyprivacy", "annoyances", "japan-ads", "japan-trackers"]
            .flatMap { BundledAdBlockLists.networkRules($0) }
        let filters = rules.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        #expect(!filters.contains { $0.hasSuffix(#"%])?"#) })
        for filter in filters where filter.contains(#"google\.com/log"#) {
            #expect(logo.range(of: filter, options: .regularExpression) == nil)
        }
    }
}
