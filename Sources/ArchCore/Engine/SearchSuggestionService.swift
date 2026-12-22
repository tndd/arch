import Foundation

/// Lightweight Google Suggest client & parser for Command Bar search suggestions (#9).
public enum SearchSuggestionService {
    public static let defaultLimit = 6

    public static func buildSuggestURL(for rawQuery: String, languageCode: String = "ja") -> URL? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(string: "https://suggestqueries.google.com/complete/search")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "hl", value: languageCode),
            URLQueryItem(name: "q", value: trimmed)
        ]
        return components?.url
    }

    /// Parses Firefox-format Google Suggest JSON: `[query, ["suggestion 1", "suggestion 2", ...]]`.
    /// Deduplicates case-insensitively, drops empty strings and exact echoes of `excludingQuery`.
    public static func parseSuggestions(
        from data: Data,
        excludingQuery rawQuery: String = "",
        limit: Int = defaultLimit
    ) -> [String] {
        guard limit > 0,
              let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count >= 2,
              let rawItems = root[1] as? [Any] else {
            return []
        }

        let excluded = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen: Set<String> = []
        if !excluded.isEmpty {
            seen.insert(excluded)
        }

        var results: [String] = []
        results.reserveCapacity(min(limit, rawItems.count))
        for item in rawItems {
            guard let text = item as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                results.append(trimmed)
                if results.count >= limit { break }
            }
        }
        return results
    }

    public static func fetchSuggestions(
        for query: String,
        languageCode: String = "ja",
        limit: Int = defaultLimit,
        session: URLSession = .shared
    ) async -> [String] {
        guard let url = buildSuggestURL(for: query, languageCode: languageCode) else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return []
            }
            return parseSuggestions(from: data, excludingQuery: query, limit: limit)
        } catch {
            return []
        }
    }
}

/// Pure candidate planner for CommandBarView so mode-switching rules are unit-testable.
public enum CommandBarCandidatePlan: Equatable, Sendable {
    case actions(filter: String)
    case recentTabs
    case url(input: String, displayURL: String)
    case search(primaryQuery: String, suggestions: [String])
}

public enum CommandBarSuggestionPlanner {
    public static func shouldFetchRemoteSuggestions(for rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(">") else { return false }
        guard let resolved = URLResolver.resolve(trimmed) else { return false }
        let isSearch = resolved.host?.contains("google.com") == true && resolved.path == "/search"
        return isSearch
    }

    public static func plan(
        rawQuery: String,
        remoteSuggestions: [String],
        maxSuggestions: Int = SearchSuggestionService.defaultLimit
    ) -> CommandBarCandidatePlan {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(">") {
            let filter = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
            return .actions(filter: filter)
        }
        if trimmed.isEmpty {
            return .recentTabs
        }
        if let resolved = URLResolver.resolve(trimmed) {
            let isSearch = resolved.host?.contains("google.com") == true && resolved.path == "/search"
            if !isSearch {
                return .url(input: trimmed, displayURL: resolved.absoluteString)
            }
        }
        let excluded = trimmed.lowercased()
        var seen: Set<String> = [excluded]
        var filtered: [String] = []
        for s in remoteSuggestions {
            let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if seen.insert(clean.lowercased()).inserted {
                filtered.append(clean)
                if filtered.count >= maxSuggestions { break }
            }
        }
        return .search(primaryQuery: trimmed, suggestions: filtered)
    }
}
