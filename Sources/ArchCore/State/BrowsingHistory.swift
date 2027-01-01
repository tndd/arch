import Foundation
import Observation

/// 履歴がブラウザ本体に頼むこと。
@MainActor
internal protocol BrowsingHistoryHost: ToastPresenting {
    var spaces: [Space] { get }
    var activeSpaceID: UUID { get }
    var spacesThemeRevision: Int { get }
    /// 低電力や高温のときは、履歴画面の先読みをしない。
    var isHistoryPreparationDeferred: Bool { get }
    func redactBehaviorLog(urls: Set<String>?)
}

extension BrowserStore: BrowsingHistoryHost {
    internal var isHistoryPreparationDeferred: Bool { systemPowerProfile.isConstrainedPower }
}

/// 閲覧履歴とアーカイブ。記録・整理・保存と、履歴画面のための先読みを受け持つ。
@MainActor
@Observable
public final class BrowsingHistory {
    public internal(set) var entries: [HistoryEntry]
    /// `entries` が変わるたびに増える番号。画面側の索引の作り直しを判断する (#145)。
    public internal(set) var revision = 0
    /// メモリ圧迫時は、履歴が更新されるまで隠れたパネルを作り直さない。
    internal var suppressedRevision: Int?
    /// 画面を閉じても残す解析結果 (#157)。
    @ObservationIgnored internal var timelineCaches: [HistoryPanelSubTab: CachedHistoryTimeline] = [:]
    @ObservationIgnored internal var prewarmTask: Task<Void, Never>?
    @ObservationIgnored internal var preparation: (key: HistorySourceKey, task: Task<Void, Never>)?
    @ObservationIgnored private var saveWorkItem: DispatchWorkItem?
    @ObservationIgnored private var saveDebouncer = SaveDebouncer(quietDelay: 2)
    @ObservationIgnored private let fileURL: URL
    /// 読めなかった履歴の退避先。
    @ObservationIgnored internal let unusableFileBackup: URL?
    @ObservationIgnored internal weak var host: (any BrowsingHistoryHost)?

    internal init(fileURL: URL) {
        self.fileURL = fileURL
        (entries, unusableFileBackup) = Self.load(from: fileURL)
    }

    /// メモリを空けるため、作り直せる解析結果を捨てる。
    internal func releaseCaches() {
        suppressedRevision = revision
        cancelPreparation()
        timelineCaches.removeAll()
    }

    public var activeEntries: [HistoryEntry] {
        entries.filter { !$0.isArchived }
    }

    public var archivedEntries: [HistoryEntry] {
        entries
            .filter(\.isArchived)
            .sorted { ($0.archivedAt ?? $0.visitedAt) > ($1.archivedAt ?? $1.visitedAt) }
    }

    public var archivedCount: Int {
        entries.reduce(into: 0) { count, entry in
            if entry.isArchived { count += 1 }
        }
    }

    /// 履歴ドロワーの初回・再展開を 0ms にするためのタブ別軽量データキャッシュ (#157)。
    internal func cachedTimeline(for tab: HistoryPanelSubTab) -> CachedHistoryTimeline {
        let key = HistorySourceKey(revision: revision, tab: tab, spacesRevision: host?.spacesThemeRevision ?? 0)
        if let cached = timelineCaches[tab], cached.key == key {
            return cached
        }
        let source = (tab == .history) ? entries : archivedEntries
        let index = HistoryTimelineBuilder.prepare(entries: source, spaces: host?.spaces ?? [])
        let defaultResult = index.result(query: "", filter: .all, bundle: true, expanded: [])
        let archivedCount = source.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
        let built = CachedHistoryTimeline(
            key: key,
            index: index,
            defaultResult: defaultResult,
            archivedCount: archivedCount
        )
        timelineCaches[tab] = built
        return built
    }

    /// 履歴・スペース更新後にデバウンス付きでバックグラウンド先読みを再実行し、
    /// 閲覧直後の Cmd+Y でもメインスレッド同期パースに落ちないようにする (#157)。
    internal func schedulePrewarm(delay: Duration = .milliseconds(250)) {
        cancelPreparation()
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.prepareIfNeeded()
        }
    }

    /// 起動後アイドル時や履歴更新後に、タイムラインキャッシュと直近 Favicon のディスク先読みをバックグラウンド実行する。
    internal func prewarm() {
        _ = preparationTask()
    }

    internal func prepareIfNeeded() async {
        await preparationTask()?.value
    }

    private var preparationKey: HistorySourceKey {
        HistorySourceKey(revision: revision, tab: .history, spacesRevision: host?.spacesThemeRevision ?? 0)
    }

    // データ先読みと非表示パネルの準備可否は同じ条件で決める。
    internal var preparationSource: HistorySourceKey? {
        guard !entries.isEmpty, host?.isHistoryPreparationDeferred != true,
              suppressedRevision != revision else { return nil }
        return preparationKey
    }

    internal func cancelPreparation() {
        prewarmTask?.cancel()
        preparation?.task.cancel()
        preparation = nil
    }

    // アイドル時の先読みとパネル準備で同じ解析処理を共有する。
    internal func preparationTask() -> Task<Void, Never>? {
        guard let key = preparationSource,
              timelineCaches[.history]?.key != key else { return nil }
        if let existing = preparation, existing.key == key { return existing.task }
        preparation?.task.cancel()
        let entriesSnapshot = entries
        let spacesSnapshot = host?.spaces ?? []
        let task = Task(priority: .utility) { [weak self] in
            defer {
                if !Task.isCancelled { self?.preparation = nil }
            }
            guard !Task.isCancelled else { return }
            guard let built = await Self.buildHistoryCache(entries: entriesSnapshot, spaces: spacesSnapshot, key: key) else { return }

            guard let self, !Task.isCancelled, self.preparationSource == key else { return }
            self.timelineCaches[.history] = built.0
            if !built.1.isEmpty {
                await FaviconCache.shared.warmMemoryCacheFromDisk(forHosts: built.1, isDarkBackground: false)
            }
        }
        preparation = (key, task)
        return task
    }

    // 同じタスクのままメインアクターを離れ、更新やメモリ圧迫によるキャンセルを解析中にも反映する。
    nonisolated private static func buildHistoryCache(
        entries: [HistoryEntry], spaces: [Space], key: HistorySourceKey
    ) async -> (CachedHistoryTimeline, [String])? {
        guard let index = try? HistoryTimelineBuilder.prepare(
            entries: entries, spaces: spaces, checkCancellation: Task.checkCancellation
        ), !Task.isCancelled else { return nil }
        let cached = CachedHistoryTimeline(
            key: key, index: index,
            defaultResult: index.result(query: "", filter: .all, bundle: true, expanded: []),
            archivedCount: entries.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
        )
        var hosts: [String] = []
        var seen = Set<String>()
        for item in index.items {
            guard !Task.isCancelled else { return nil }
            if let host = item.host, !host.isEmpty, seen.insert(host).inserted {
                hosts.append(host)
                if hosts.count == 60 { break }
            }
        }
        return (cached, hosts)
    }

    public func record(title: String, urlString: String, spaceID: UUID? = nil) {
        guard urlString.hasPrefix("http://") || urlString.hasPrefix("https://") else { return }

        // If the most recent active (non-archived) entry has the exact same URL within the last 2 minutes,
        // update its title in place without touching archived bookmarks.
        if let firstIdx = entries.firstIndex(where: { !$0.isArchived }),
           entries[firstIdx].urlString == urlString,
           Date().timeIntervalSince(entries[firstIdx].visitedAt) < 120 {
            if !title.isEmpty && entries[firstIdx].title != title {
                entries[firstIdx].title = title
                let entry = entries[firstIdx]
                updateCache { cached in
                    guard let index = cached.index.replacingTitle(at: firstIdx, entry: entry, spaces: host?.spaces ?? []),
                          let result = cached.defaultResult.replacingTitle(with: index.items[firstIdx]) else { return nil }
                    return (index, result)
                }
            }
            return
        }

        let entry = HistoryEntry(
            title: title,
            urlString: urlString,
            visitedAt: Date(),
            spaceID: spaceID ?? host?.activeSpaceID
        )
        entries.insert(entry, at: 0)

        // Cap non-archived entries at 2,000 entries while preserving archived entries.
        var activeCount = 0
        entries.removeAll { item in
            if item.isArchived { return false }
            activeCount += 1
            return activeCount > 2000
        }
        updateCache(newHost: URLResolver.host(for: entry.url)) {
            let index = $0.index.prepending(entry: entry, spaces: host?.spaces ?? [])
            return (index, index.result(query: "", filter: .all, bundle: true, expanded: []))
        }
    }

    /// 読み込み中に届いた題名を、直近の訪問へ反映する。題名の変化は新しい訪問ではない。
    /// 未読数などで変わり続ける題名を追わないよう、仮の題名か訪問直後の記録だけを直す。
    internal func updateTitle(_ title: String, urlString: String, now: Date = Date()) {
        guard let index = entries.prefix(50).firstIndex(where: { !$0.isArchived && $0.urlString == urlString }),
              entries[index].title != title,
              entries[index].title == urlString || now.timeIntervalSince(entries[index].visitedAt) < 30 else { return }
        entries[index].title = title
        let entry = entries[index]
        updateCache { cached in
            guard let updated = cached.index.replacingTitle(at: index, entry: entry, spaces: host?.spaces ?? []),
                  let result = cached.defaultResult.replacingTitle(with: updated.items[index]) else { return nil }
            return (updated, result)
        }
    }

    private func updateCache(
        newHost: String? = nil,
        update: (CachedHistoryTimeline) -> (HistoryTimelineBuilder.Index, HistoryTimelineBuilder.Result)?
    ) {
        let previousKey = preparationKey
        revision += 1
        scheduleSave()
        guard let cached = timelineCaches[.history], cached.key == previousKey,
              let (index, result) = update(cached) else {
            schedulePrewarm()
            return
        }
        let key = preparationKey
        timelineCaches[.history] = CachedHistoryTimeline(
            key: key, index: index, defaultResult: result, archivedCount: cached.archivedCount
        )
        guard let host = newHost, !host.isEmpty else { return }
        cancelPreparation()
        guard preparationSource != nil else { return }
        prewarmTask = Task {
            guard !Task.isCancelled else { return }
            await FaviconCache.shared.warmMemoryCacheFromDisk(forHosts: [host], isDarkBackground: false)
        }
    }

    public func toggleArchive(_ id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[idx].isArchived {
            unarchive(id)
        } else {
            archive(id)
        }
    }

    public func archive(_ id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }), !entries[idx].isArchived else { return }
        entries[idx].isArchived = true
        entries[idx].archivedAt = Date()
        revision += 1
        scheduleSave()
        schedulePrewarm()
        host?.showToast(L10n.tr("アーカイブにマークしました"), actionTitle: L10n.tr("元に戻す")) { [weak self] in
            self?.unarchive(id)
        }
    }

    public func archive(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let now = Date()
        var changed = 0
        for idx in entries.indices where ids.contains(entries[idx].id) && !entries[idx].isArchived {
            entries[idx].isArchived = true
            entries[idx].archivedAt = now
            changed += 1
        }
        guard changed > 0 else { return }
        revision += 1
        scheduleSave()
        schedulePrewarm()
        host?.presentToast(L10n.tr("\(changed) 件をアーカイブに追加しました"))
    }

    public func unarchive(_ id: UUID) {
        unarchive([id])
    }

    public func unarchive(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for idx in entries.indices where entries[idx].isArchived && ids.contains(entries[idx].id) {
            entries[idx].isArchived = false
            entries[idx].archivedAt = nil
            changed = true
        }
        guard changed else { return }
        revision += 1
        scheduleSave()
        schedulePrewarm()
    }

    public func delete(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        host?.redactBehaviorLog(urls: [entries.remove(at: index).urlString])
        revision += 1
        scheduleSave()
        schedulePrewarm()
    }

    public func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let before = entries.count
        let removedURLs = Set(entries.lazy.filter { ids.contains($0.id) }.map(\.urlString))
        entries.removeAll { ids.contains($0.id) }
        let removed = before - entries.count
        guard removed > 0 else { return }
        revision += 1
        scheduleSave()
        schedulePrewarm()
        host?.redactBehaviorLog(urls: removedURLs)
        host?.presentToast(L10n.tr("\(removed) 件の履歴を削除しました"))
    }

    public func clear(includeArchived: Bool = false) {
        if includeArchived {
            entries.removeAll()
        } else {
            entries.removeAll { !$0.isArchived }
        }
        revision += 1
        scheduleSave()
        schedulePrewarm()
        host?.redactBehaviorLog(urls: nil)
        host?.presentToast(L10n.tr("履歴を消去しました"))
    }

    public func clearArchived() {
        let before = entries.count
        entries.removeAll { $0.isArchived }
        guard entries.count != before else { return }
        revision += 1
        scheduleSave()
        schedulePrewarm()
        host?.presentToast(L10n.tr("アーカイブを消去しました"))
    }

    // MARK: - 自動整理

    private static let autoArchiveRetention: TimeInterval = 30 * 86_400

    /// 自動整理したタブを加える。一覧は訪問順なので、最後に見た時刻の位置へ入れる。
    internal func addAutoArchived(_ added: [HistoryEntry], now: Date = Date()) {
        entries.removeAll { $0.isAutoArchived && $0.isArchived && now.timeIntervalSince($0.archivedAt ?? now) > Self.autoArchiveRetention }
        for entry in added {
            let index = entries.firstIndex { $0.visitedAt <= entry.visitedAt } ?? entries.count
            entries.insert(entry, at: index)
        }
        revision += 1
        scheduleSave()
        schedulePrewarm()
    }

    internal func discard(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        revision += 1
        scheduleSave()
        schedulePrewarm()
    }

    // MARK: - 保存

    internal func scheduleSave() {
        saveWorkItem?.cancel()
        let item = Self.makeSaveWorkItem(entries: entries, url: fileURL)
        saveWorkItem = item
        BrowserStore.persistenceQueue.asyncAfter(deadline: .now() + saveDebouncer.delay(), execute: item)
    }

    /// 予約中の保存を取り消し、いまの内容を書く処理を返す。終了前の同期保存に使う。
    internal func takePendingWrite() -> @Sendable () -> Void {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        saveDebouncer.reset()
        let entries = entries, url = fileURL
        return { Self.write(entries, to: url) }
    }

    nonisolated private static func makeSaveWorkItem(
        entries: [HistoryEntry],
        url: URL
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            write(entries, to: url)
        }
    }

    /// 読めない履歴は退避してから空で始める。次の保存で元のファイルを失わないため。
    internal static func load(from url: URL) -> (entries: [HistoryEntry], backup: URL?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], nil) }
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return ([], BrowserStore.backupUnusableFile(at: url))
        }
        return (entries, nil)
    }

    nonisolated private static func write(_ entries: [HistoryEntry], to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
