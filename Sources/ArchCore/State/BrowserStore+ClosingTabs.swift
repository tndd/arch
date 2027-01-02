import AppKit
import Foundation
import SwiftUI

// MARK: - タブを閉じる・開き直す

extension BrowserStore {
    internal func selectFallbackActiveTab(inSpaceAt sIdx: Int, excluding tabID: UUID) {
        if let partner = spaces[sIdx].split?.partner(of: tabID), tab(withID: partner) != nil {
            spaces[sIdx].activeTabID = partner
            return
        }
        let ordered = orderedVisibleTabs(in: spaces[sIdx])
        if let nextLoaded = ordered.first(where: { $0.id != tabID && loadedTabIDs.contains($0.id) }) {
            spaces[sIdx].activeTabID = nextLoaded.id
        } else if let nextToday = spaces[sIdx].todayTabs.first(where: { $0.id != tabID }) {
            spaces[sIdx].activeTabID = nextToday.id
        } else {
            spaces[sIdx].activeTabID = nil
        }
    }

    /// Arc-style Cmd+W:
    /// - Today tabs are closed and removed from the sidebar.
    /// - Pinned/Favorite tabs stay in the sidebar, their WebView is unloaded, they reset to their fixed home URL, and focus moves to another open tab (or empty canvas).
    public func closeOrSleepTab(_ tabID: UUID) {
        guard let tab = tab(withID: tabID) else { return }
        guard tab.isPinned || tab.isFavorite else {
            deleteTab(tabID)
            return
        }
        let wasActive = (activeTab?.id == tabID)
        if wasActive {
            dismissTransientPopovers()
        }
        celebrateClosing([tabID])
        logBehavior("tabSlept", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab.urlString, title: tab.title, detail: "pinnedOrFavorite")
        clearTabTranslation(for: tabID)
        mutateTab(tabID) { tab, _ in tab.resetToPinnedHome() }

        // Switch active focus BEFORE tearing down the old WKWebView so native fullscreen
        // windows transition responder/compositor ownership cleanly without stalling (#93).
        for sIdx in spaces.indices where spaces[sIdx].activeTabID == tabID {
            selectFallbackActiveTab(inSpaceAt: sIdx, excluding: tabID)
        }
        removeFromSplits(tabID)
        unloadWebView(for: tabID, reason: "closeOrSleepPinned")
        if wasActive {
            presentActiveTab()
        }
        pulses.trigger(tabID)
        showToast(L10n.string("toast.returnedToStock"))
        scheduleSave()
    }

    /// Permanently removes a tab (including pinned/favorite tabs) from the sidebar.
    public func deleteTab(_ tabID: UUID, recordForReopen: Bool = true, celebrates: Bool = true) {
        guard let location = locateTab(tabID), let closing = tab(withID: tabID) else { return }
        let wasActive = (activeTab?.id == tabID)
        if wasActive {
            dismissTransientPopovers()
        }
        if celebrates { celebrateClosing([tabID]) }
        let removed = removalSnapshot(of: [tabID])
        let owningSpaceID = spaceID(ofTab: tabID) ?? activeSpaceID
        if recordForReopen {
            pushClosedTabRecord(ClosedTabRecord(tab: closing, spaceID: owningSpaceID))
        }
        logBehavior("tabClosed", tabID: tabID, spaceID: owningSpaceID, url: closing.urlString, title: closing.title)

        switch location {
        case .favorite(let fIdx):
            sharedFavorites.remove(at: fIdx)
            for sIdx in spaces.indices where spaces[sIdx].activeTabID == tabID {
                spaces[sIdx].activeTabID = spaces[sIdx].split?.partner(of: tabID) ?? orderedVisibleTabs(in: spaces[sIdx]).first?.id
            }
        case .space(let sIdx, let tIdx):
            let nextID = spaces[sIdx].activeTabID == tabID ? neighborTabID(of: tabID, inSpaceAt: sIdx) : nil
            spaces[sIdx].tabs.remove(at: tIdx)
            if spaces[sIdx].activeTabID == tabID {
                spaces[sIdx].activeTabID = nextID
            }
        }
        removeFromSplits(tabID)
        releaseClosedTab(tabID, reason: "tabDeleted")
        if wasActive {
            presentActiveTab()
        }
        pruneSelectedTabIDs()
        scheduleSave()
        // Today タブは閉じるのが日常なので通知しない。固定していたものを消したときだけ戻せるようにする。
        if recordForReopen, closing.isPinned || closing.isFavorite {
            showUndoToast(L10n.tr("「\(closing.displayTitle)」を削除しました"), restoring: removed)
        }
    }

    /// サイドバーの見た目の並びで隣にあるタブ。折りたたんだフォルダの中は選ばない。
    internal func neighborTabID(of tabID: UUID, inSpaceAt sIdx: Int) -> UUID? {
        if let partner = spaces[sIdx].split?.partner(of: tabID) { return partner }
        let visible = spaces[sIdx].orderedVisibleTabs.map(\.id)
        guard let position = visible.firstIndex(of: tabID) else {
            return visible.first ?? sharedFavorites.first?.id
        }
        if visible.indices.contains(position + 1) { return visible[position + 1] }
        return position > 0 ? visible[position - 1] : sharedFavorites.first?.id
    }

    internal func pushClosedTabRecord(_ record: ClosedTabRecord) {
        guard !record.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        closedTabStack.append(record)
        if closedTabStack.count > Self.maxClosedTabStackCount {
            closedTabStack.removeFirst(closedTabStack.count - Self.maxClosedTabStackCount)
        }
    }

    public var canReopenClosedTab: Bool {
        !closedTabStack.isEmpty
    }

    /// Reopens the most recently closed tab from `closedTabStack` (`⌘⇧T`, #81).
    @discardableResult
    public func reopenLastClosedTab() -> BrowserTab? {
        while let record = closedTabStack.popLast() {
            guard let url = URL(string: record.urlString) else { continue }
            let targetSpaceIndex: Int
            let spaceStillExists: Bool
            if let idx = spaces.firstIndex(where: { $0.id == record.spaceID && !$0.isArchived }) {
                targetSpaceIndex = idx
                spaceStillExists = true
            } else {
                targetSpaceIndex = activeSpaceIndex
                spaceStillExists = false
            }
            let targetSpaceID = spaces[targetSpaceIndex].id
            let validFolderID: UUID? = {
                guard spaceStillExists, let fID = record.folderID else { return nil }
                return spaces[targetSpaceIndex].folders.contains(where: { $0.id == fID }) ? fID : nil
            }()

            isCommandBarPresented = false
            dismissTransientPopovers()

            let restored = openTab(
                url: url,
                inSpaceID: targetSpaceID,
                activate: true,
                isPinned: record.isFavorite ? false : record.isPinned,
                isFavorite: record.isFavorite,
                folderID: record.isFavorite ? nil : validFolderID,
                sessionProfileID: record.sessionProfileID
            )
            suspendedPages.move(from: record.tabID, to: restored.id)
            mutateTab(restored.id) { tab, _ in
                if !record.title.isEmpty {
                    tab.title = record.title
                }
                tab.customTitle = record.customTitle
                if let pinnedURL = record.pinnedURLString, tab.isPinned || tab.isFavorite {
                    tab.pinnedURLString = pinnedURL
                }
                if let pinnedTitle = record.pinnedTitle, tab.isPinned || tab.isFavorite {
                    tab.pinnedTitle = pinnedTitle
                }
                tab.pinnedFaviconURLString = record.pinnedFaviconURLString
                tab.faviconURLString = record.faviconURLString
                tab.warmupPolicy = record.warmupPolicy
                tab.lastInitialLoadDurationMs = record.lastInitialLoadDurationMs
            }
            scheduleSave()
            showToast(L10n.tr("閉じたタブを復元しました"))
            return tab(withID: restored.id) ?? restored
        }
        return nil
    }

    public func deleteTabs(_ tabIDs: [UUID]) {
        let unique = orderedTabIDs(from: Set(tabIDs))
        let removed = removalSnapshot(of: unique)
        // まとめて閉じたときは、音も段も 1 回分にする。
        celebrateClosing(unique)
        for id in unique {
            deleteTab(id, celebrates: false)
        }
        clearTabSelection()
        if removed.count > 1 {
            showUndoToast(L10n.tr("\(removed.count) 個のタブを削除しました"), restoring: removed)
        }
    }

    public func closeTab(_ tabID: UUID) {
        closeOrSleepTab(tabID)
    }

    public func closeActiveTab() {
        if let tab = activeTab {
            closeOrSleepTab(tab.id)
        }
    }

    /// 閉じる前に呼び、行があった場所へ演出を重ねる。
    private func celebrateClosing(_ tabIDs: [UUID]) {
        let existing = tabIDs.filter { tab(withID: $0) != nil }
        guard !existing.isEmpty else { return }
        delight.tabsClosed(existing)
    }

    internal func clearTabTranslation(for id: UUID) {
        translator.statuses.removeValue(forKey: id)
        translator.detectedLanguages.removeValue(forKey: id)
        translator.cancel(forTab: id)
    }

    internal func releaseClosedTab(_ id: UUID, reason: String) {
        unloadWebView(for: id, reason: reason)
        pulses.clear(id)
        tabStatuses.remove(id)
        clearTabTranslation(for: id)
    }

    /// 今のスペースのフロー（Today）だけを閉じる。ストック、フォルダ、グリッド、ほかのスペースには触れない。
    public func clearTodayTabs() {
        guard let sIdx = spaces.firstIndex(where: { $0.id == activeSpaceID }) else { return }
        let owningSpaceID = spaces[sIdx].id
        let todaySnapshot = spaces[sIdx].todayTabs
        let toRemove = todaySnapshot.map(\.id)
        guard !toRemove.isEmpty else { return }
        let removed = removalSnapshot(of: toRemove)
        delight.cleared(todaySnapshot)
        let clearedIDs = Set(toRemove)
        let removesActive = spaces[sIdx].activeTabID.map(clearedIDs.contains) ?? false
        let partner = spaces[sIdx].activeTabID
            .flatMap { spaces[sIdx].split?.partner(of: $0) }
            .flatMap { clearedIDs.contains($0) || tab(withID: $0) == nil ? nil : $0 }
        if removesActive {
            dismissTransientPopovers()
        }
        // Push in reverse visual order so repeated `⌘⇧T` reopens from the top of the cleared list.
        for tab in todaySnapshot.reversed() {
            pushClosedTabRecord(ClosedTabRecord(tab: tab, spaceID: owningSpaceID))
        }
        for id in toRemove {
            let tab = tabForLog(id)
            logBehavior("tabClosed", tabID: id, spaceID: owningSpaceID, url: tab?.urlString, title: tab?.title, detail: "clearToday")
            removeFromSplits(id)
            releaseClosedTab(id, reason: "clearToday")
        }
        spaces[sIdx].tabs.removeAll { clearedIDs.contains($0.id) }
        // 見ていたタブも消した時は、空の画面にする。ストックやグリッドのタブを勝手に開かない。
        // 分割で隣に見えていたタブだけは、そのまま残す。
        if removesActive {
            spaces[sIdx].activeTabID = partner
            presentActiveTab()
        }
        pruneSelectedTabIDs()
        scheduleSave()
        showUndoToast(L10n.string("toast.clearedFlowTabs"), restoring: removed)
    }
}
