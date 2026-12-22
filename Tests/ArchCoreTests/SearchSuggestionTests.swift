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
}
