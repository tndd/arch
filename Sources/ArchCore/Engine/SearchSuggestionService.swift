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

public struct CommandBarTabCandidate: Equatable, Sendable {
    public let tabID: UUID
    public let spaceID: UUID
    public let spaceName: String
    public let title: String
    public let customTitle: String?
    public let urlString: String
    public let isFavorite: Bool
    public let lastAccessedAt: Date

    public init(
        tabID: UUID,
        spaceID: UUID,
        spaceName: String,
        title: String,
        customTitle: String? = nil,
        urlString: String,
        isFavorite: Bool = false,
        lastAccessedAt: Date = Date()
    ) {
        self.tabID = tabID
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.title = title
        self.customTitle = customTitle
        self.urlString = urlString
        self.isFavorite = isFavorite
        self.lastAccessedAt = lastAccessedAt
    }
}

public struct CommandBarHistoryCandidate: Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let customTitle: String?
    public let urlString: String
    public let visitedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        customTitle: String? = nil,
        urlString: String,
        visitedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.customTitle = customTitle
        self.urlString = urlString
        self.visitedAt = visitedAt
    }
}

public struct CommandBarLocalMatches: Equatable, Sendable {
    public let tabs: [CommandBarTabCandidate]
    public let history: [CommandBarHistoryCandidate]

    public init(tabs: [CommandBarTabCandidate], history: [CommandBarHistoryCandidate]) {
        self.tabs = tabs
        self.history = history
    }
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

    /// Incrementally matches open tabs (all Spaces + Grid) and browsing history against `rawQuery`,
    /// searching `customTitle`, `title`, and `urlString`, ranking exact/prefix matches highest,
    /// and deduplicating history URLs already represented by open tabs or earlier history hits (#83).
    public static func matchLocalCandidates(
        rawQuery: String,
        openTabs: [CommandBarTabCandidate],
        history: [CommandBarHistoryCandidate],
        maxTabs: Int = 3,
        maxHistory: Int = 3
    ) -> CommandBarLocalMatches {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(">") else {
            return CommandBarLocalMatches(tabs: [], history: [])
        }
        let tokens = trimmed
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else {
            return CommandBarLocalMatches(tabs: [], history: [])
        }

        // 1. Score & rank open tabs (deduped by tabID)
        var seenTabIDs = Set<UUID>()
        var scoredTabs: [(tab: CommandBarTabCandidate, score: Int)] = []
        for tab in openTabs where seenTabIDs.insert(tab.tabID).inserted {
            if let score = matchScore(
                tokens: tokens,
                customTitle: tab.customTitle,
                title: tab.title,
                urlString: tab.urlString,
                extraField: tab.spaceName
            ) {
                let totalScore = score + (tab.isFavorite ? 4 : 0)
                scoredTabs.append((tab, totalScore))
            }
        }
        scoredTabs.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.tab.lastAccessedAt > rhs.tab.lastAccessedAt
        }
        let topTabs = Array(scoredTabs.prefix(max(0, maxTabs)).map(\.tab))

        // 2. Score & rank history, deduplicating normalized URLs against matched open tabs and itself
        var seenURLKeys = Set(topTabs.map { normalizedURLKey($0.urlString) })
        var scoredHistory: [(entry: CommandBarHistoryCandidate, score: Int)] = []
        for entry in history {
            if let score = matchScore(
                tokens: tokens,
                customTitle: entry.customTitle,
                title: entry.title,
                urlString: entry.urlString,
                extraField: nil
            ) {
                scoredHistory.append((entry, score))
            }
        }
        scoredHistory.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.visitedAt > rhs.entry.visitedAt
        }
        var topHistory: [CommandBarHistoryCandidate] = []
        for candidate in scoredHistory {
            let key = normalizedURLKey(candidate.entry.urlString)
            guard !key.isEmpty, seenURLKeys.insert(key).inserted else { continue }
            topHistory.append(candidate.entry)
            if topHistory.count >= max(0, maxHistory) { break }
        }

        return CommandBarLocalMatches(tabs: topTabs, history: topHistory)
    }

    private static func matchScore(
        tokens: [String],
        customTitle: String?,
        title: String,
        urlString: String,
        extraField: String?
    ) -> Int? {
        let customLower = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let titleLower = title.lowercased()
        let urlLower = urlString.lowercased()
        let hostLower = (URL(string: urlString)?.host ?? "").lowercased()
        let extraLower = extraField?.lowercased() ?? ""

        var total = 0
        for token in tokens {
            var tokenScore = 0
            if !customLower.isEmpty {
                if customLower == token {
                    tokenScore = max(tokenScore, 140)
                } else if customLower.hasPrefix(token) {
                    tokenScore = max(tokenScore, 120)
                } else if customLower.contains(token) {
                    tokenScore = max(tokenScore, 80)
                }
            }
            if titleLower == token {
                tokenScore = max(tokenScore, 125)
            } else if titleLower.hasPrefix(token) {
                tokenScore = max(tokenScore, 100)
            } else if titleLower.contains(token) {
                tokenScore = max(tokenScore, 60)
            }
            if !hostLower.isEmpty {
                let bareHost = hostLower.hasPrefix("www.") ? String(hostLower.dropFirst(4)) : hostLower
                if bareHost.hasPrefix(token) || hostLower.hasPrefix(token) {
                    tokenScore = max(tokenScore, 90)
                } else if hostLower.contains(token) {
                    tokenScore = max(tokenScore, 50)
                }
            }
            if urlLower.contains(token) {
                tokenScore = max(tokenScore, 35)
            }
            if !extraLower.isEmpty && extraLower.contains(token) {
                tokenScore = max(tokenScore, 15)
            }
            guard tokenScore > 0 else { return nil }
            total += tokenScore
        }
        return total
    }

    private static func normalizedURLKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return trimmed.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path == "/" {
            components.path = ""
        } else if components.path.hasSuffix("/") {
            components.path = String(components.path.dropLast())
        }
        return (components.string ?? trimmed).lowercased()
    }
}
