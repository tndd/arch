import Foundation

extension BrowserStore {
    // MARK: - フローの自動整理

    /// しばらく開いていないフロー（Today）のタブを閉じ、履歴のアーカイブへ移す。
    @discardableResult
    public func archiveStaleFlowTabs(now: Date = Date()) -> Int {
        guard powerSettings.flowArchiveHours > 0 else { return 0 }
        let limit = TimeInterval(powerSettings.flowArchiveHours) * 3600
        var staleIDs: [UUID] = []
        for space in spaces where !space.isArchived {
            for tab in space.todayTabs {
                // 機能を有効にする前の放置時間は数えない。更新した直後に古いタブが一斉に消えるため。
                let idleSince = max(tab.lastAccessedAt, powerSettings.flowArchiveSince)
                guard now.timeIntervalSince(idleSince) >= limit,
                      tab.id != space.activeTabID, space.split?.contains(tab.id) != true,
                      tab.id != backgroundVideoID, !isAudibleTab(tab.id, now: now),
                      let url = tab.url, ManagedWebTab.isWebNavigationURL(url) else { continue }
                staleIDs.append(tab.id)
            }
        }
        guard !staleIDs.isEmpty else { return 0 }

        let removed = removalSnapshot(of: staleIDs)
        let entries = removed.map { item in
            HistoryEntry(
                title: item.tab.displayTitle,
                urlString: item.tab.urlString,
                visitedAt: item.tab.lastAccessedAt,
                spaceID: spaceID(ofTab: item.tab.id),
                isArchived: true,
                archivedAt: now,
                isAutoArchived: true
            )
        }
        for item in removed {
            let owner = spaceID(ofTab: item.tab.id)
            if let owner { pushClosedTabRecord(ClosedTabRecord(tab: item.tab, spaceID: owner)) }
            logBehavior("tabClosed", tabID: item.tab.id, spaceID: owner, url: item.tab.urlString, title: item.tab.title, detail: "flowArchive")
            releaseClosedTab(item.tab.id, reason: "flowArchive")
        }
        let stale = Set(staleIDs)
        for index in spaces.indices { spaces[index].tabs.removeAll { stale.contains($0.id) } }
        history.addAutoArchived(entries, now: now)
        pruneSelectedTabIDs()
        scheduleSave()

        showToast(
            L10n.tr("使っていないタブ \(removed.count) 個をアーカイブしました"),
            actionTitle: L10n.tr("元に戻す")
        ) { [weak self] in
            self?.restoreRemovedTabs(removed)
            self?.history.discard(Set(entries.map(\.id)))
        }
        return removed.count
    }
}
