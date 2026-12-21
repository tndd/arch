import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §2 "AdBlock Rules & Custom Filters" と §3 "WKContentRuleList compilation" からの移行。
// 対応表:
//   "AdBlock builds >50 rules"                                   -> buildsMoreThan50Rules()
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
    private func makeSettings() -> AdBlockSettings {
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

    @Test("AdBlock builds >50 rules")
    func buildsMoreThan50Rules() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
        #expect(compiled.ruleCount > 50)
    }

    @Test("AdBlock parses global cosmetic filter")
    func parsesGlobalCosmeticFilter() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
        #expect(compiled.cosmeticSelectors.contains(".custom-banner"))
    }

    @Test("AdBlock parses domain cosmetic filter")
    func parsesDomainCosmeticFilter() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
        #expect(compiled.domainCosmeticSelectors["news.test"]?.contains(".promo-box") == true)
    }

    @Test("AdBlock parses ||domain^ custom rule")
    func parsesDomainAnchorCustomRule() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
        #expect(compiled.contentRuleListJSON.contains("custom-ad\\\\.test"))
    }

    @Test("AdBlock encodes unless-domain whitelist")
    func encodesUnlessDomainWhitelist() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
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

    @Test("WebKit WKContentRuleListStore compiles rules without error")
    func contentRuleListCompiles() async {
        let (ruleList, _) = await AdBlockEngine.compileContentRuleList(from: makeSettings())
        #expect(ruleList != nil)
    }

    @Test("AdBlock script includes YouTube json-prune & instant skip")
    func scriptIncludesYouTubePruneAndSkip() {
        let adSettings = makeSettings()
        let compiled = AdBlockEngine.buildRules(from: adSettings)
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(ytScript.contains("adPlacements") && ytScript.contains("ytp-skip-ad-button"))
    }

    @Test("YouTube AdBlocker avoids idle 120ms polling and uses MutationObserver")
    func avoidsIdlePolling() {
        let adSettings = makeSettings()
        let compiled = AdBlockEngine.buildRules(from: adSettings)
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(!ytScript.contains("setInterval(handleYouTubePlayerAd, 120)") && ytScript.contains("MutationObserver") && ytScript.contains("visibilitychange"))
    }

    @Test("AdBlock avoids tripping YouTube anti-adblock network canaries")
    func avoidsNetworkCanaries() {
        let compiled = AdBlockEngine.buildRules(from: makeSettings())
        #expect(!compiled.contentRuleListJSON.contains("ctier=L") && !compiled.contentRuleListJSON.contains("log_event") && compiled.contentRuleListJSON.contains("*youtube.com"))
    }

    @Test("YouTube AdBlocker avoids #player-ads honeypot and includes uBO anti-stall hooks")
    func avoidsHoneypot() {
        let adSettings = makeSettings()
        let compiled = AdBlockEngine.buildRules(from: adSettings)
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(!compiled.contentRuleListJSON.contains("#player-ads") && ytScript.contains("onAbnormalityDetected") && ytScript.contains("onSnackbarMessage") && ytScript.contains("get_watch"))
    }

    @Test("YouTube AdBlocker collapses parent rich-item/section ad wrappers (Polymer + 2026 Wiz)")
    func collapsesParentWrappers() {
        let adSettings = makeSettings()
        let compiled = AdBlockEngine.buildRules(from: adSettings)
        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        #expect(ytScript.contains("ytwAdSlotRendererHost") && ytScript.contains("ytdRichItemRendererHighlightBorder") && ytScript.contains("ytd-rich-section-renderer:not(:has(ytd-rich-shelf-renderer))"))
    }
}
