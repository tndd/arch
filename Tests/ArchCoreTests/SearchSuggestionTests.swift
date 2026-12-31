import Foundation
import Testing
import ArchCore

@Suite("SearchSuggestion")
struct SearchSuggestionTests {
    @Test("SearchSuggestionService parses Japanese Google Suggest JSON, deduplicates, and excludes exact query")
    func parsesJapaneseAndDeduplicates() {
        let json = """
        ["swift", ["Swift", "swift testing", "SwiftUI 入門", "swift testing", "", "  ", "swift concurrency", "swift package manager"]]
        """
        let parsed = SearchSuggestionService.parseSuggestions(
            from: Data(json.utf8),
            excludingQuery: "swift",
            limit: 3
        )
        #expect(parsed == ["swift testing", "SwiftUI 入門", "swift concurrency"])
    }

    @Test("SearchSuggestionService tolerates empty and malformed JSON payloads")
    func toleratesMalformedPayloads() {
        #expect(SearchSuggestionService.parseSuggestions(from: Data("[]".utf8)).isEmpty)
        #expect(SearchSuggestionService.parseSuggestions(from: Data("not-json".utf8)).isEmpty)
        #expect(SearchSuggestionService.parseSuggestions(from: Data(#"["q", []]"#.utf8)).isEmpty)
        #expect(SearchSuggestionService.buildSuggestURL(for: "   ") == nil)
        #expect(SearchSuggestionService.buildSuggestURL(for: "東京 天気")?.host == "suggestqueries.google.com")
    }

    @Test("CommandBarSuggestionPlanner switches between recent tabs, search suggestions, URLs, and actions")
    func plansCommandBarModes() {
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "", remoteSuggestions: ["ignored"]) == .recentTabs)
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: " ", remoteSuggestions: ["ignored"]) == .historyMode(query: ""))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "   ", remoteSuggestions: ["ignored"]) == .modePicker(filter: ""))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "> dark", remoteSuggestions: []) == .actions(filter: "dark"))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "github.com/tndd/arch", remoteSuggestions: ["github"]) == .url(input: "github.com/tndd/arch", displayURL: "https://github.com/tndd/arch"))

        let searchPlan = CommandBarSuggestionPlanner.plan(
            rawQuery: "天気",
            remoteSuggestions: ["天気", "天気 東京", "天気 明日", "天気 東京"]
        )
        #expect(searchPlan == .search(primaryQuery: "天気", suggestions: ["天気 東京", "天気 明日"]))
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: "天気") == true)
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: "https://github.com") == false)
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: ">pin") == false)
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: "") == false)
    }

    @Test("CommandBarSuggestionPlanner matches open tabs and history across title, URL, and customTitle with ranking and deduplication (#83)")
    func incrementalTabAndHistorySearchRankingAndDedup() {
        let now = Date()
        let spaceA = UUID()
        let spaceB = UUID()

        let tabCustom = CommandBarTabCandidate(
            tabID: UUID(),
            spaceID: spaceA,
            spaceName: "Work",
            title: "Dashboard",
            customTitle: "Billing Portal",
            urlString: "https://console.cloud.example/projects/123",
            isFavorite: false,
            lastAccessedAt: now.addingTimeInterval(-300)
        )
        let tabTitle = CommandBarTabCandidate(
            tabID: UUID(),
            spaceID: spaceB,
            spaceName: "Personal",
            title: "GitHub — tndd/arch",
            customTitle: nil,
            urlString: "https://github.com/tndd/arch",
            isFavorite: true,
            lastAccessedAt: now.addingTimeInterval(-10)
        )
        let tabURLOnly = CommandBarTabCandidate(
            tabID: UUID(),
            spaceID: spaceA,
            spaceName: "Work",
            title: "Issues",
            customTitle: nil,
            urlString: "https://github.com/tndd/other-repo/issues",
            isFavorite: false,
            lastAccessedAt: now.addingTimeInterval(-50)
        )

        let histDuplicateOfOpenTab = CommandBarHistoryCandidate(
            title: "GitHub — tndd/arch",
            urlString: "https://github.com/tndd/arch/",
            visitedAt: now
        )
        let histUnique = CommandBarHistoryCandidate(
            title: "GitHub Actions Docs",
            urlString: "https://docs.github.com/actions",
            visitedAt: now.addingTimeInterval(-60)
        )
        let histDuplicateOfUnique = CommandBarHistoryCandidate(
            title: "GitHub Actions Docs Old",
            urlString: "https://docs.github.com/actions/",
            visitedAt: now.addingTimeInterval(-600)
        )

        // 1. customTitle match ranks first
        let customHits = CommandBarSuggestionPlanner.matchLocalCandidates(
            rawQuery: "billing",
            openTabs: [tabCustom, tabTitle, tabURLOnly],
            history: [histDuplicateOfOpenTab, histUnique]
        )
        #expect(customHits.tabs.map(\.tabID) == [tabCustom.tabID])
        #expect(customHits.history.isEmpty)

        // 2. Prefix title match outranks URL-only match, and history deduplicates open-tab URLs + trailing slashes
        let githubHits = CommandBarSuggestionPlanner.matchLocalCandidates(
            rawQuery: "github",
            openTabs: [tabCustom, tabTitle, tabURLOnly],
            history: [histDuplicateOfOpenTab, histUnique, histDuplicateOfUnique]
        )
        #expect(githubHits.tabs.map(\.tabID) == [tabTitle.tabID, tabURLOnly.tabID])
        #expect(githubHits.history.map(\.id) == [histUnique.id])

        // 3. Multi-token query matches across title + URL
        let multiToken = CommandBarSuggestionPlanner.matchLocalCandidates(
            rawQuery: "github arch",
            openTabs: [tabCustom, tabTitle, tabURLOnly],
            history: [histUnique]
        )
        #expect(multiToken.tabs.map(\.tabID) == [tabTitle.tabID])
        #expect(multiToken.history.isEmpty)

        // 4. Action mode (`>`) returns no local tab/history hits
        let actionHits = CommandBarSuggestionPlanner.matchLocalCandidates(
            rawQuery: ">github",
            openTabs: [tabTitle],
            history: [histUnique]
        )
        #expect(actionHits.tabs.isEmpty)
        #expect(actionHits.history.isEmpty)
    }

    @Test("空スペース1回で履歴モード、2回でモード選択、全角スペースにも対応する (#158)")
    func leadingSpaceModeSwitching() {
        // 半角・全角スペース1回 -> 履歴モード
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger(" ") == .history(query: ""))
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger(" swift") == .history(query: "swift"))
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("　履歴") == .history(query: "履歴"))

        // 半角・全角スペース2回以上 -> モード選択
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("  ") == .modePicker(filter: ""))
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("  st") == .modePicker(filter: "st"))
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("　　calc") == .modePicker(filter: "calc"))
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("   タブ") == .modePicker(filter: "タブ"))

        // 通常クエリはトリガーなし
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("") == nil)
        #expect(CommandBarSuggestionPlanner.detectLeadingSpaceTrigger("swift") == nil)

        // プランナー連携とリモートサジェスト抑止
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: " ", remoteSuggestions: ["ignored"]) == .historyMode(query: ""))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: " git", remoteSuggestions: ["ignored"]) == .historyMode(query: "git"))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "  ", remoteSuggestions: ["ignored"]) == .modePicker(filter: ""))
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "foo", remoteSuggestions: [], activeMode: .stock) == .specialMode(mode: .stock, query: "foo"))
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: " swift") == false)
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: "  ") == false)
        #expect(CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: "swift", activeMode: .tabs) == false)

        // 選択可能モード5種の確認
        #expect(CommandBarSpecialMode.pickerModes == [.stock, .tabs, .archive, .actions, .calc])
        #expect(CommandBarSpecialMode.stock.matches(filter: "st"))
        #expect(CommandBarSpecialMode.calc.matches(filter: "計算"))
    }

    @Test("ストック・タブ検索は全スペース横断でフォルダ名も含めて絞り込む (#158)")
    func crossSpaceStockAndTabModeFiltering() {
        let now = Date()
        let space1 = UUID()
        let space2 = UUID()

        let fav = CommandBarTabCandidate(
            tabID: UUID(), spaceID: space1, spaceName: "Personal",
            title: "YouTube", urlString: "https://youtube.com",
            isFavorite: true, isPinned: false, lastAccessedAt: now.addingTimeInterval(-300)
        )
        let stockInOtherSpace = CommandBarTabCandidate(
            tabID: UUID(), spaceID: space2, spaceName: "Work",
            title: "API Docs", urlString: "https://api.example.com",
            isFavorite: false, isPinned: true, folderName: "Backend",
            lastAccessedAt: now.addingTimeInterval(-100)
        )
        let flowTab = CommandBarTabCandidate(
            tabID: UUID(), spaceID: space2, spaceName: "Work",
            title: "Scratchpad", urlString: "https://notes.example.com",
            isFavorite: false, isPinned: false, lastAccessedAt: now
        )
        let all = [fav, stockInOtherSpace, flowTab]

        // stockOnly はフロータブを除外し、共有グリッド＋別スペースのストックを横断取得
        let stockAll = CommandBarSuggestionPlanner.filterTabsForMode(rawQuery: "", candidates: all, stockOnly: true)
        #expect(stockAll.map(\.tabID) == [fav.tabID, stockInOtherSpace.tabID])

        // フォルダ名での絞り込み
        let byFolder = CommandBarSuggestionPlanner.filterTabsForMode(rawQuery: "backend", candidates: all, stockOnly: true)
        #expect(byFolder.map(\.tabID) == [stockInOtherSpace.tabID])

        // タブ横断検索はフロー・ストック・グリッド全件を対象にする
        let tabsAll = CommandBarSuggestionPlanner.filterTabsForMode(rawQuery: "", candidates: all, stockOnly: false)
        #expect(tabsAll.map(\.tabID) == [flowTab.tabID, stockInOtherSpace.tabID, fav.tabID])
    }

    @Test("QuickCalculatorは安全な純Swiftパーサで四則・括弧・累乗・全角入力を評価し不正入力でクラッシュしない (#158)")
    func quickCalculatorEvaluation() {
        #expect(QuickCalculator.evaluate("(1980 + 500) * 1.1") == 2728.0)
        #expect(QuickCalculator.evaluate("100 ÷ 4 × 3") == 75.0)
        #expect(QuickCalculator.evaluate("２＾１０") == 1024.0)
        #expect(QuickCalculator.evaluate("1,200 + 300") == 1500.0)
        #expect(QuickCalculator.format(2728.0) == "2,728")
        #expect(QuickCalculator.rawCopyString(2728.0) == "2728")
        #expect(QuickCalculator.format(0.1 + 0.2) == "0.3")
        #expect(QuickCalculator.evaluate("-5 + 12") == 7.0)
        #expect(QuickCalculator.evaluate("10 % 3") == 1.0)

        // 不正入力・ゼロ除算はクラッシュせず nil
        #expect(QuickCalculator.evaluate("1 / 0") == nil)
        #expect(QuickCalculator.evaluate("1 +") == nil)
        #expect(QuickCalculator.evaluate("hello") == nil)
        #expect(QuickCalculator.evaluate("((1+2)") == nil)
        #expect(QuickCalculator.evaluate("") == nil)
    }

    @Test("QuickCalculatorは単項符号と累乗の優先順位および大数を安全に処理する (#158)")
    func quickCalculatorPrecedenceAndLargeNumbers() {
        #expect(QuickCalculator.evaluate("-2^2") == -4)
        #expect(QuickCalculator.evaluate("(-2)^2") == 4)
        #expect(QuickCalculator.evaluate("2^-3") == 0.125)
        #expect(QuickCalculator.evaluate("2^3^2") == 512)

        if let huge = QuickCalculator.evaluate("10^20") {
            let formatted = QuickCalculator.format(huge)
            let copied = QuickCalculator.rawCopyString(huge)
            #expect(!formatted.isEmpty && !formatted.contains("inf"))
            #expect(!copied.isEmpty && !copied.contains("inf"))
        } else {
            Issue.record("10^20 の評価に失敗")
        }
    }
}
