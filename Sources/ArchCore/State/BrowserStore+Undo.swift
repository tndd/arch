import Foundation
import SwiftUI
@preconcurrency import WebKit

/// 削除したタブと元の位置。「元に戻す」で同じ場所へ戻すために使う。
internal struct RemovedTab {
    enum Place {
        case favorites(index: Int)
        case space(id: UUID, index: Int)
    }
    let tab: BrowserTab
    let place: Place
    let wasActive: Bool
}

extension BrowserStore {
    internal static let undoWindow: Duration = .seconds(10)

    // MARK: - タブの「元に戻す」

    internal func removalSnapshot(of tabIDs: [UUID]) -> [RemovedTab] {
        let activeID = activeTab?.id
        return tabIDs.compactMap { id in
            guard let location = locateTab(id), let tab = tab(withID: id) else { return nil }
            switch location {
            case .favorite(let index):
                return RemovedTab(tab: tab, place: .favorites(index: index), wasActive: id == activeID)
            case .space(let sIdx, let tIdx):
                return RemovedTab(tab: tab, place: .space(id: spaces[sIdx].id, index: tIdx), wasActive: id == activeID)
            }
        }
    }

    internal func showUndoToast(_ message: String, restoring removed: [RemovedTab]) {
        showToast(message, actionTitle: L10n.tr("元に戻す")) { [weak self] in
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                self?.restoreRemovedTabs(removed)
            }
        }
    }

    internal func restoreRemovedTabs(_ removed: [RemovedTab]) {
        delight.cancel()
        func index(_ item: RemovedTab) -> Int {
            switch item.place {
            case .favorites(let index), .space(_, let index): return index
            }
        }
        // 元の位置は削除前の並びなので、前から順に戻せば同じ並びになる。
        for item in removed.sorted(by: { index($0) < index($1) }) where tab(withID: item.tab.id) == nil {
            switch item.place {
            case .favorites(let index):
                sharedFavorites.insert(item.tab, at: min(index, sharedFavorites.count))
            case .space(let spaceID, let index):
                guard let sIdx = spaces.firstIndex(where: { $0.id == spaceID }) else { continue }
                var tab = item.tab
                if let folderID = tab.folderID, !spaces[sIdx].folders.contains(where: { $0.id == folderID }) {
                    tab.folderID = nil
                }
                spaces[sIdx].tabs.insert(tab, at: min(index, spaces[sIdx].tabs.count))
            }
            touchLastAccessed(tabID: item.tab.id, at: Date())
            closedTabStack.removeAll { $0.tabID == item.tab.id }
            pulses.trigger(item.tab.id)
        }
        if let active = removed.first(where: \.wasActive), tab(withID: active.tab.id) != nil {
            selectTab(active.tab.id, inSpaceID: spaceID(ofTab: active.tab.id))
        }
        scheduleSave()
    }

    // MARK: - スペースの「元に戻す」

    internal func restoreDeletedSpace(_ space: Space, at index: Int, wasActive: Bool) {
        guard !spaces.contains(where: { $0.id == space.id }) else { return }
        spaces.insert(space, at: min(index, spaces.count))
        pendingWebsiteDataRemovals.remove(space.profileID)
        spacesThemeRevision += 1
        if wasActive { selectSpace(space.id) }
        scheduleSave()
        history.schedulePrewarm()
    }

    // MARK: - 使わなくなったサイトデータ

    /// 削除したスペースやセッションの Cookie とログイン情報を消す。「元に戻す」の間は待ち、
    /// 途中で終了しても次の起動で続けられるよう、対象を状態ファイルに残す。
    internal func scheduleWebsiteDataRemoval(_ profileID: UUID) {
        pendingWebsiteDataRemovals.insert(profileID)
        scheduleSave()
        guard websiteDataRemover != nil else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            await self?.removeUnusedWebsiteData()
        }
    }

    internal func removeUnusedWebsiteData() async {
        guard let websiteDataRemover else { return }
        for id in pendingWebsiteDataRemovals {
            if !isWebsiteDataInUse(id) {
                do {
                    try await websiteDataRemover(id)
                } catch {
                    // 終了しきっていない WebView が使っている場合など。次の起動でもう一度試す。
                    logBehavior("websiteDataRemovalFailed", detail: error.localizedDescription)
                    continue
                }
            }
            pendingWebsiteDataRemovals.remove(id)
        }
        scheduleSave()
    }

    internal func isWebsiteDataInUse(_ id: UUID) -> Bool {
        favoritesProfileID == id
            || spaces.contains { $0.profileID == id }
            || sessionProfiles.contains { $0.id == id }
            || (sharedFavorites + spaces.flatMap(\.tabs)).contains { $0.sessionProfileID == id }
    }
}
