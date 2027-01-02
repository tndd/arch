import Foundation
import Observation

extension Space {
    /// タブとフォルダを除いた、名前・色・設定だけのスペース。
    internal var outline: Space {
        var copy = self
        copy.tabs = []
        copy.folders = []
        copy.activeTabID = nil
        copy.split = nil
        return copy
    }
}

/// 窓の枠まわりが見る、タブの中身を含まない状態。
///
/// `BrowserStore.spaces` はタブの題名が 1 つ変わるだけでも、読んでいる画面すべてを計算し直させる。
/// ここでは値が本当に変わった時だけ知らせる。
@MainActor
@Observable
internal final class ChromeState {
    private(set) var spaces: [Space] = []
    /// 選択中のスペースの中身。ほかのスペースのタブの変化では知らせない。
    private(set) var activeSpace: Space?
    private(set) var activeTabID: UUID?
    private(set) var activeTabURLString: String?
    private(set) var split: TabSplit?
    private(set) var hasDownloads = false
    private(set) var activeDownloadCount = 0

    func update(spaces newSpaces: [Space], activeSpace newActive: Space, activeTab: BrowserTab?, split newSplit: TabSplit?) {
        let outlines = newSpaces.map(\.outline)
        if spaces != outlines { spaces = outlines }
        if activeSpace != newActive { activeSpace = newActive }
        if activeTabID != activeTab?.id { activeTabID = activeTab?.id }
        if activeTabURLString != activeTab?.urlString { activeTabURLString = activeTab?.urlString }
        if split != newSplit { split = newSplit }
    }

    func update(downloads: [DownloadItem]) {
        if hasDownloads == downloads.isEmpty { hasDownloads = !downloads.isEmpty }
        let count = downloads.count { $0.status == .downloading }
        if activeDownloadCount != count { activeDownloadCount = count }
    }
}

/// タブごとの状態。1 つのタブの変化で、ほかの行を計算し直させない。
@MainActor
internal final class TabStatusTable {
    @MainActor
    @Observable
    internal final class Entry {
        fileprivate(set) var isLoaded = false
        fileprivate(set) var isMuted = false
        fileprivate(set) var isMultiSelected = false
    }

    private var entries: [UUID: Entry] = [:]

    subscript(_ id: UUID) -> Entry {
        if let entry = entries[id] { return entry }
        let entry = Entry()
        entries[id] = entry
        return entry
    }

    func loadedChanged(from old: Set<UUID>, to new: Set<UUID>) {
        for id in old.symmetricDifference(new) { self[id].isLoaded = new.contains(id) }
    }

    func mutedChanged(from old: Set<UUID>, to new: Set<UUID>) {
        for id in old.symmetricDifference(new) { self[id].isMuted = new.contains(id) }
    }

    /// 複数選択として見せるのは 2 つ以上選んだ時だけ。
    func selectionChanged(from old: Set<UUID>, to new: Set<UUID>) {
        let old = old.count > 1 ? old : [], new = new.count > 1 ? new : []
        for id in old.symmetricDifference(new) { self[id].isMultiSelected = new.contains(id) }
    }

    func remove(_ id: UUID) {
        guard let entry = entries[id], !entry.isLoaded, !entry.isMuted, !entry.isMultiSelected else { return }
        entries[id] = nil
    }
}
