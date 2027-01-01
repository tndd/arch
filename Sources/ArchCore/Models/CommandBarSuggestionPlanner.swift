import Foundation

/// Pure candidate planner for CommandBarView so mode-switching rules are unit-testable.
public enum CommandBarCandidatePlan: Equatable, Sendable {
    case actions(filter: String)
    case historyMode(query: String)
    case modePicker(filter: String)
    case specialMode(mode: CommandBarSpecialMode, query: String)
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
    public let isPinned: Bool
    public let folderName: String?
    public let lastAccessedAt: Date

    public init(
        tabID: UUID,
        spaceID: UUID,
        spaceName: String,
        title: String,
        customTitle: String? = nil,
        urlString: String,
        isFavorite: Bool = false,
        isPinned: Bool = false,
        folderName: String? = nil,
        lastAccessedAt: Date = Date()
    ) {
        self.tabID = tabID
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.title = title
        self.customTitle = customTitle
        self.urlString = urlString
        self.isFavorite = isFavorite
        self.isPinned = isPinned
        self.folderName = folderName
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
    private static func isSpaceChar(_ ch: Character) -> Bool {
        ch == " " || ch == "\u{3000}"
    }

    /// 先頭スペースの個数から履歴モード (1個) / モード選択 (2個以上) を判定する (#158)。
    public static func detectLeadingSpaceTrigger(_ rawInput: String) -> CommandBarLeadingSpaceTrigger? {
        var count = 0
        var idx = rawInput.startIndex
        while idx < rawInput.endIndex && isSpaceChar(rawInput[idx]) {
            count += 1
            idx = rawInput.index(after: idx)
        }
        guard count > 0 else { return nil }
        let remainder = String(rawInput[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if count == 1 {
            return .history(query: remainder)
        }
        return .modePicker(filter: remainder)
    }

    public static func shouldFetchRemoteSuggestions(
        for rawQuery: String,
        activeMode: CommandBarSpecialMode? = nil
    ) -> Bool {
        guard activeMode == nil else { return false }
        if detectLeadingSpaceTrigger(rawQuery) != nil { return false }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(">") else { return false }
        guard let resolved = URLResolver.resolve(trimmed) else { return false }
        let isSearch = resolved.host?.contains("google.com") == true && resolved.path == "/search"
        return isSearch
    }

    public static func plan(
        rawQuery: String,
        remoteSuggestions: [String],
        activeMode: CommandBarSpecialMode? = nil,
        maxSuggestions: Int = SearchSuggestionService.defaultLimit
    ) -> CommandBarCandidatePlan {
        if let activeMode {
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if activeMode == .actions {
                return .actions(filter: trimmed.lowercased())
            }
            return .specialMode(mode: activeMode, query: trimmed)
        }
        if let trigger = detectLeadingSpaceTrigger(rawQuery) {
            switch trigger {
            case .history(let query):
                return .historyMode(query: query)
            case .modePicker(let filter):
                return .modePicker(filter: filter)
            }
        }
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

    /// 専用モード（ストック横断 / タブ横断）向けのタブ検索。クエリが空ならアクセス順で返す (#158)。
    public static func filterTabsForMode(
        rawQuery: String,
        candidates: [CommandBarTabCandidate],
        stockOnly: Bool,
        limit: Int = 12
    ) -> [CommandBarTabCandidate] {
        let filteredSource = candidates.filter { candidate in
            stockOnly ? (candidate.isFavorite || candidate.isPinned) : true
        }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenTabIDs = Set<UUID>()
        if trimmed.isEmpty {
            return Array(
                filteredSource
                    .filter { seenTabIDs.insert($0.tabID).inserted }
                    .sorted { lhs, rhs in
                        if lhs.isFavorite != rhs.isFavorite && stockOnly { return lhs.isFavorite }
                        return lhs.lastAccessedAt > rhs.lastAccessedAt
                    }
                    .prefix(max(0, limit))
            )
        }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(tab: CommandBarTabCandidate, score: Int)] = []
        for tab in filteredSource where seenTabIDs.insert(tab.tabID).inserted {
            let extra = [tab.spaceName, tab.folderName].compactMap { $0 }.joined(separator: " ")
            if let score = matchScore(
                tokens: tokens,
                customTitle: tab.customTitle,
                title: tab.title,
                urlString: tab.urlString,
                extraField: extra
            ) {
                scored.append((tab, score + (tab.isFavorite ? 4 : 0)))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.tab.lastAccessedAt > rhs.tab.lastAccessedAt
        }
        return Array(scored.prefix(max(0, limit)).map(\.tab))
    }

    /// 専用モード（履歴 / アーカイブ）向けの検索。クエリが空なら新しい順で返す (#158)。
    public static func filterHistoryForMode(
        rawQuery: String,
        history: [CommandBarHistoryCandidate],
        limit: Int = 12
    ) -> [CommandBarHistoryCandidate] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenURLKeys = Set<String>()
        if trimmed.isEmpty {
            var results: [CommandBarHistoryCandidate] = []
            for entry in history.sorted(by: { $0.visitedAt > $1.visitedAt }) {
                let key = normalizedURLKey(entry.urlString)
                guard !key.isEmpty, seenURLKeys.insert(key).inserted else { continue }
                results.append(entry)
                if results.count >= max(0, limit) { break }
            }
            return results
        }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(entry: CommandBarHistoryCandidate, score: Int)] = []
        for entry in history {
            if let score = matchScore(
                tokens: tokens,
                customTitle: entry.customTitle,
                title: entry.title,
                urlString: entry.urlString,
                extraField: nil
            ) {
                scored.append((entry, score))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.visitedAt > rhs.entry.visitedAt
        }
        var results: [CommandBarHistoryCandidate] = []
        for candidate in scored {
            let key = normalizedURLKey(candidate.entry.urlString)
            guard !key.isEmpty, seenURLKeys.insert(key).inserted else { continue }
            results.append(candidate.entry)
            if results.count >= max(0, limit) { break }
        }
        return results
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

    internal static func normalizedURLKey(_ raw: String) -> String {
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
