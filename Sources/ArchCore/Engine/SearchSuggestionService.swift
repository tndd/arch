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
        session: URLSession = .archIsolated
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

/// コマンドバーの先頭スペースで起動する特殊モード (#158)。
public enum CommandBarSpecialMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case history
    case stock
    case tabs
    case archive
    case actions
    case calc

    /// 空スペース 2 回で表示するモード選択一覧。
    public static let pickerModes: [CommandBarSpecialMode] = [
        .stock, .tabs, .archive, .actions, .calc
    ]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .history: return "履歴"
        case .stock:   return "ストック"
        case .tabs:    return "タブ"
        case .archive: return "アーカイブ"
        case .actions: return "アクション"
        case .calc:    return "クイック計算"
        }
    }

    public var subtitle: String {
        switch self {
        case .history: return "閲覧履歴を検索（スペース 1 回）"
        case .stock:   return "全スペース横断でストック・グリッドを検索"
        case .tabs:    return "全スペース横断で開いているタブを検索"
        case .archive: return "アーカイブ済みの履歴を検索"
        case .actions: return "ブラウザ操作・コマンドを実行"
        case .calc:    return "数式を計算して結果をコピー"
        }
    }

    public var placeholder: String {
        switch self {
        case .history: return "履歴を検索…（もう 1 回スペースでモード選択）"
        case .stock:   return "全スペースのストック・フォルダを検索…"
        case .tabs:    return "全スペースのタブを検索…"
        case .archive: return "アーカイブ済み履歴を検索…"
        case .actions: return "コマンドを検索…"
        case .calc:    return "例: (1980 + 500) * 1.1"
        }
    }

    public var iconName: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .stock:   return "pin.fill"
        case .tabs:    return "rectangle.on.rectangle"
        case .archive: return "archivebox.fill"
        case .actions: return "command"
        case .calc:    return "function"
        }
    }

    public var searchAliases: [String] {
        switch self {
        case .history: return ["履歴", "history", "rireki", "h"]
        case .stock:   return ["ストック", "stock", "pin", "grid", "s"]
        case .tabs:    return ["タブ", "tab", "tabs", "t"]
        case .archive: return ["アーカイブ", "archive", "bookmark", "a"]
        case .actions: return ["アクション", "action", "actions", "command", ">"]
        case .calc:    return ["計算", "クイック計算", "calc", "calculator", "math", "="]
        }
    }

    public func matches(filter rawFilter: String) -> Bool {
        let f = rawFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !f.isEmpty else { return true }
        return searchAliases.contains { $0.lowercased().contains(f) }
    }
}

/// 先頭スペース入力の判定結果 (#158)。
public enum CommandBarLeadingSpaceTrigger: Equatable, Sendable {
    /// 先頭スペース 1 回 → 履歴モード（`query` は先頭 1 スペースを除いた文字列）。
    case history(query: String)
    /// 先頭スペース 2 回以上 → モード選択画面（`filter` は絞り込み語）。
    case modePicker(filter: String)
}

/// 純 Swift の安全な数式評価エンジン（ObjC `NSExpression` のクラッシュを回避、#158）。
/// 対応演算子: `+`, `-`, `*` (`×`), `/` (`÷`), `%`, `^`, 括弧 `()`, 単項 `+/-`, 小数, カンマ区切り, 全角数字・記号。
public enum QuickCalculator {
    public static func evaluate(_ rawInput: String) -> Double? {
        let normalized = normalize(rawInput)
        guard !normalized.isEmpty else { return nil }
        // 数字も括弧も演算子も含まない単なる文字列は弾く
        guard normalized.contains(where: { $0.isNumber }) else { return nil }

        var parser = Parser(input: Array(normalized))
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              value.isFinite else {
            return nil
        }
        return value
    }

    private static func cleanDouble(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        // 0.1 + 0.2 のような二進浮動小数点誤差のみを安全に除去し、大数でのオーバーフロー・仮数部劣化を防ぐ
        if abs(value) < 1e12 {
            let rounded = (value * 1_000_000_000_000).rounded() / 1_000_000_000_000
            return rounded == 0 ? 0 : rounded
        }
        return value == 0 ? 0 : value
    }

    public static func format(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let cleaned = cleanDouble(value)
        if abs(cleaned) >= 1e15 || (abs(cleaned) > 0 && abs(cleaned) < 1e-9) {
            return String(cleaned)
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 10
        formatter.usesGroupingSeparator = abs(cleaned) >= 1000
        return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
    }

    public static func rawCopyString(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let cleaned = cleanDouble(value)
        if abs(cleaned) >= 1e15 || (abs(cleaned) > 0 && abs(cleaned) < 1e-9) {
            return String(cleaned)
        }
        if cleaned.truncatingRemainder(dividingBy: 1) == 0 && abs(cleaned) < 9_007_199_254_740_992 {
            return String(Int64(cleaned))
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 10
        return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
    }

    private static func normalize(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            // 全角英数・記号 (FF01..FF5E) を半角へ変換
            if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E,
               let half = UnicodeScalar(scalar.value - 0xFEE0) {
                result.unicodeScalars.append(half)
                continue
            }
            switch scalar {
            case "×", "✕": result.append("*")
            case "÷": result.append("/")
            case "−", "ー": result.append("-")
            case " ", "\t", "\n", "\r", "\u{3000}", ",":
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private struct Parser {
        let chars: [Character]
        var idx: Int = 0

        init(input: [Character]) {
            self.chars = input
        }

        var isAtEnd: Bool { idx >= chars.count }
        var current: Character? { isAtEnd ? nil : chars[idx] }

        mutating func parseExpression() -> Double? {
            guard var left = parseTerm() else { return nil }
            while let ch = current, ch == "+" || ch == "-" {
                idx += 1
                guard let right = parseTerm() else { return nil }
                left = (ch == "+") ? (left + right) : (left - right)
            }
            return left
        }

        mutating func parseTerm() -> Double? {
            guard var left = parseUnary() else { return nil }
            while let ch = current, ch == "*" || ch == "/" || ch == "%" {
                idx += 1
                guard let right = parseUnary() else { return nil }
                if ch == "*" {
                    left *= right
                } else if ch == "/" {
                    guard right != 0 else { return nil }
                    left /= right
                } else {
                    guard right != 0 else { return nil }
                    left = left.truncatingRemainder(dividingBy: right)
                }
            }
            return left
        }

        mutating func parseUnary() -> Double? {
            if let ch = current, ch == "+" || ch == "-" {
                idx += 1
                guard let operand = parseUnary() else { return nil }
                return ch == "-" ? -operand : operand
            }
            return parsePower()
        }

        mutating func parsePower() -> Double? {
            guard let base = parsePrimary() else { return nil }
            if current == "^" {
                idx += 1
                // 右辺は単項符号を許す（例: 2^-3 = 0.125）一方、-2^2 は -(2^2) = -4 になる標準数学の優先順位
                guard let exp = parseUnary() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func parsePrimary() -> Double? {
            guard let ch = current else { return nil }
            if ch == "(" {
                idx += 1
                guard let val = parseExpression(), current == ")" else { return nil }
                idx += 1
                return val
            }
            let start = idx
            var seenDot = false
            while let c = current {
                if c.isNumber {
                    idx += 1
                } else if c == "." && !seenDot {
                    seenDot = true
                    idx += 1
                } else {
                    break
                }
            }
            guard idx > start else { return nil }
            return Double(String(chars[start..<idx]))
        }
    }
}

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
