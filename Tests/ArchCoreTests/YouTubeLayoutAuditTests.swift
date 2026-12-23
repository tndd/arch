import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §21 / §22 / live 監査 からの移行。
// 対応表:
//   "YouTubeLayoutAudit detector catches hollow HighlightBorder/ytwAdSlot placeholder boxes & column holes" -> detectorCatchesHollowCards()
//   "AdBlockEngine collapses 2026 Wiz (.ytwAdSlotRendererHost / HighlightBorder) & Polymer ad cards without gaps" -> collapsesAdCardsWithoutGaps()
//   "AdBlockEngine strips feed adSlotRenderer/statementBannerRenderer items from ytInitialData & JSON.parse"    -> stripsFeedAdsFromJSON()
//   "Refactored AdBlock hides ads without data-arch-* DOM attributes, tolerates malformed selectors, and supports custom YouTube :has() rules" -> stealthAndResilience()
//   "Live YouTube search & rich-grid pages pass YouTubeLayoutAudit with zero hollow cards or ad leaks" -> liveYouTubeAudit()
//   ※ live 監査は旧 ArchCheck でも `--live-youtube` 引数指定時のみ実行。移行後は環境変数 ARCH_RUN_LIVE_YOUTUBE が無い限り無効化する。
@Suite(
    "YouTubeLayoutAudit",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ARCH_SKIP_SLOW_TESTS"] != "1")
)
struct YouTubeLayoutAuditTests {

    @MainActor
    @Test("YouTubeLayoutAudit detector catches hollow HighlightBorder/ytwAdSlot placeholder boxes & column holes")
    func detectorCatchesHollowCards() async {
        let (detectorOK, _, _) = await YouTubeAuditHelpers.runYouTubeHollowCardRegressionSuite()
        #expect(detectorOK)
    }

    @MainActor
    @Test("AdBlockEngine collapses 2026 Wiz (.ytwAdSlotRendererHost / HighlightBorder) & Polymer ad cards without gaps")
    func collapsesAdCardsWithoutGaps() async {
        let (_, collapsesOK, _) = await YouTubeAuditHelpers.runYouTubeHollowCardRegressionSuite()
        #expect(collapsesOK)
    }

    @MainActor
    @Test("AdBlockEngine strips feed adSlotRenderer/statementBannerRenderer items from ytInitialData & JSON.parse")
    func stripsFeedAdsFromJSON() async {
        let (_, _, prunedOK) = await YouTubeAuditHelpers.runYouTubeHollowCardRegressionSuite()
        #expect(prunedOK)
    }

    @MainActor
    @Test("Refactored AdBlock hides ads without data-arch-* DOM attributes, tolerates malformed selectors, and supports custom YouTube :has() rules")
    func stealthAndResilience() async {
        let ok = await YouTubeAuditHelpers.runRefactoredAdBlockStealthAndResilienceCheck()
        #expect(ok)
    }

    @MainActor
    @Test(
        "Live YouTube search & rich-grid pages pass YouTubeLayoutAudit with zero hollow cards or ad leaks",
        .enabled(if: ProcessInfo.processInfo.environment["ARCH_RUN_LIVE_YOUTUBE"] != nil)
    )
    func liveYouTubeAudit() async {
        let ok = await YouTubeAuditHelpers.runLiveYouTubeAudit()
        #expect(ok)
    }
}
