import Foundation

// タブの読み込み状態など、履歴の表示に無関係なスペースの変更を除外する。
struct HistorySourceKey: Equatable {
    struct Badge: Equatable {
        let id: UUID
        let name: String
        let themeColor: SpaceThemeColor

        init(_ space: Space) {
            id = space.id
            name = space.name
            themeColor = space.themeColor
        }
    }
    let revision: Int
    let tab: HistoryPanelSubTab
    let spacesRevision: Int

    init(revision: Int, tab: HistoryPanelSubTab, spacesRevision: Int) {
        self.revision = revision
        self.tab = tab
        self.spacesRevision = spacesRevision
    }
}

/// ドロワーを閉じてもデータ側の解析インデックスだけを軽量保持し、Cmd+Y 再展開を 0ms にするキャッシュ (#157)。
struct CachedHistoryTimeline {
    let key: HistorySourceKey
    let index: HistoryTimelineBuilder.Index
    let defaultResult: HistoryTimelineBuilder.Result
    let archivedCount: Int
}

struct HistoryPanelState {
    private(set) var index: HistoryTimelineBuilder.Index?
    private(set) var result = HistoryTimelineBuilder.Result() {
        didSet {
            positions.removeAll(keepingCapacity: true)
            order.removeAll(keepingCapacity: true)
        }
    }
    private(set) var archivedCount = 0
    private var positions: [Int] = []
    private var order: [String: Int] = [:]
    private var query = ""
    private var filter = HistorySpaceFilter.all
    private var organize = false

    init() {}

    init(cached: CachedHistoryTimeline) {
        self.index = cached.index
        self.archivedCount = cached.archivedCount
        self.result = cached.defaultResult
    }

    mutating func apply(cached: CachedHistoryTimeline) {
        self.index = cached.index
        self.archivedCount = cached.archivedCount
        self.query = ""
        self.filter = .all
        self.organize = false
        self.result = cached.defaultResult
    }

    mutating func reload(entries: [HistoryEntry], spaces: [Space]) {
        index = HistoryTimelineBuilder.prepare(entries: entries, spaces: spaces)
        archivedCount = entries.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
    }

    mutating func update(query: String, filter: HistorySpaceFilter, organize: Bool, expanded: Set<String>) {
        guard let index else { return }
        self.query = query
        self.filter = filter
        self.organize = organize
        let bundle = !organize && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        result = index.result(query: query, filter: filter, bundle: bundle, expanded: expanded)
    }

    // キーボード操作が始まるまでは全行の ID 文字列と逆引き辞書を作らない。
    private mutating func prepareOrderIfNeeded() {
        guard positions.isEmpty else { return }
        for (offset, row) in result.rows.enumerated() {
            if case .dayHeader = row { continue }
            order[row.id] = positions.count
            positions.append(offset)
        }
    }

    func targets(_ selection: Set<UUID>, query: String, filter: HistorySpaceFilter) -> Set<UUID> {
        guard organize, self.query == query, self.filter == filter else { return [] }
        return result.visibleSelection(selection)
    }

    mutating func next(after id: String?, offset: Int) -> String? {
        prepareOrderIfNeeded()
        guard !positions.isEmpty else { return nil }
        let start = id.flatMap { order[$0] } ?? (offset >= 0 ? -1 : positions.count)
        let next = min(max(start + offset, 0), positions.count - 1)
        return result.rows[positions[next]].id
    }

    mutating func row(_ id: String?) -> HistoryTimelineRow? {
        guard let index = rowIndex(for: id) else { return nil }
        return result.rows[index]
    }

    mutating func rowIndex(for id: String?) -> Int? {
        guard let id else { return nil }
        prepareOrderIfNeeded()
        guard let i = order[id] else { return nil }
        return positions[i]
    }
}
