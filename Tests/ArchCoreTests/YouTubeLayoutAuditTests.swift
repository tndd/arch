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
    .enabled(if: TestTiers.isHeavyEnabled)
)
struct YouTubeLayoutAuditTests {
    // 同じ WKWebView + AdBlock コンパイルの検証を 3 テストで重複実行せず 1 回だけ走らせる。
    @MainActor
    private static var cachedHollowCardResult: (detectorOK: Bool, collapsesOK: Bool, prunedOK: Bool)?

    @MainActor
    private static func hollowCardResult() async -> (detectorOK: Bool, collapsesOK: Bool, prunedOK: Bool) {
        if let cached = cachedHollowCardResult {
            return cached
        }
        let result = await YouTubeAuditHelpers.runYouTubeHollowCardRegressionSuite()
        cachedHollowCardResult = result
        return result
    }

    @MainActor
    @Test("YouTubeLayoutAudit detector catches hollow HighlightBorder/ytwAdSlot placeholder boxes & column holes")
    func detectorCatchesHollowCards() async {
        let result = await Self.hollowCardResult()
        #expect(result.detectorOK)
    }

    @MainActor
    @Test("AdBlockEngine collapses 2026 Wiz (.ytwAdSlotRendererHost / HighlightBorder) & Polymer ad cards without gaps")
    func collapsesAdCardsWithoutGaps() async {
        let result = await Self.hollowCardResult()
        #expect(result.collapsesOK)
    }

    @MainActor
    @Test("AdBlockEngine strips feed adSlotRenderer/statementBannerRenderer items from ytInitialData & JSON.parse")
    func stripsFeedAdsFromJSON() async {
        let result = await Self.hollowCardResult()
        #expect(result.prunedOK)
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
        .enabled(if: TestTiers.isLiveYouTubeEnabled)
    )
    func liveYouTubeAudit() async {
        let ok = await YouTubeAuditHelpers.runLiveYouTubeAudit()
        #expect(ok)
    }
}
