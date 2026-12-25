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
        #expect(CommandBarSuggestionPlanner.plan(rawQuery: "   ", remoteSuggestions: ["ignored"]) == .recentTabs)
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
}
