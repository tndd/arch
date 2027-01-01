import Foundation

extension BrowserStore {
    // MARK: - Single-Tab Relocation (Delegates to Unified Bulk Helpers)

    public func moveTab(_ tabID: UUID, toFolderID folderID: UUID?) {
        moveTabsToPinned([tabID], folderID: folderID, before: nil)
    }

    /// Moves a tab into the cross-Space shared Favorites grid (or reorders within it),
    /// optionally placing it at the position of `targetTabID`.
    public func moveTabToFavorites(_ tabID: UUID, before targetTabID: UUID? = nil) {
        moveTabsToFavorites([tabID], before: targetTabID)
    }

    /// Moves a tab into Pinned (or a specific folder) in the active Space, optionally placing it at `targetTabID`.
    public func moveTabToPinned(_ tabID: UUID, folderID: UUID?, before targetTabID: UUID? = nil) {
        moveTabsToPinned([tabID], folderID: folderID, before: targetTabID)
    }

    /// Moves a tab into Today (unpinned) in the active Space, optionally placing it at `targetTabID`.
    public func moveTabToToday(_ tabID: UUID, before targetTabID: UUID? = nil) {
        moveTabsToToday([tabID], before: targetTabID)
    }

    /// Drops `sourceTabID` onto `targetTabID`, matching the target's section (shared Favorites / Pinned / Folder / Today)
    /// and reordering seamlessly just like Arc.
    public func reorderOrMoveTab(_ sourceTabID: UUID, onto targetTabID: UUID) {
        guard sourceTabID != targetTabID else { return }
        reorderOrMoveTabs([sourceTabID], onto: targetTabID)
    }

    // MARK: - Unified Tab Relocation (#73)

    private func deduplicatedTabIDs(_ tabIDs: [UUID]) -> ([UUID], Set<UUID>) {
        var uniqueIDs: [UUID] = []
        var seen: Set<UUID> = []
        for id in tabIDs where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        return (uniqueIDs, seen)
    }

    private func applyPinnedMetadata(to tab: inout BrowserTab, folderID: UUID?, in space: inout Space) {
        tab.isPinned = true
        tab.isFavorite = false
        tab.folderID = folderID
        if tab.pinnedURLString == nil {
            tab.pinnedURLString = tab.urlString
            tab.pinnedTitle = tab.title
            tab.pinnedFaviconURLString = tab.faviconURLString
        }
        if let folderID, let fIdx = space.folders.firstIndex(where: { $0.id == folderID }) {
            space.folders[fIdx].isExpanded = true
        }
    }

    private func applyFavoriteMetadata(to tab: inout BrowserTab) {
        tab.isFavorite = true
        tab.isPinned = false
        tab.folderID = nil
        if tab.pinnedURLString == nil {
            tab.pinnedURLString = tab.urlString
            tab.pinnedTitle = tab.title
            tab.pinnedFaviconURLString = tab.faviconURLString
        }
    }

    private func applyTodayMetadata(to tab: inout BrowserTab) {
        tab.isPinned = false
        tab.isFavorite = false
        tab.folderID = nil
        tab.pinnedURLString = nil
        tab.pinnedTitle = nil
        tab.pinnedFaviconURLString = nil
    }

    private func relocateTabsInActiveSpace(
        _ tabIDs: [UUID],
        before targetTabID: UUID?,
        mutate: (inout BrowserTab, inout Space) -> Void
    ) {
        let (uniqueIDs, seen) = deduplicatedTabIDs(tabIDs)
        guard !uniqueIDs.isEmpty else { return }

        let sIdx = activeSpaceIndex
        let effectiveTargetID = targetTabID.flatMap { seen.contains($0) ? nil : $0 }
        let originalTargetIdx = effectiveTargetID.flatMap { tid in
            spaces[sIdx].tabs.firstIndex(where: { $0.id == tid })
        }

        var movingBeforeTargetCount = 0
        var movingTabs: [BrowserTab] = []

        for id in uniqueIDs {
            if let fIdx = sharedFavorites.firstIndex(where: { $0.id == id }) {
                var tab = sharedFavorites.remove(at: fIdx)
                prewarmingFavoriteTabIDs.remove(id)
                warmFrozenTabIDs.remove(id)
                for otherIdx in spaces.indices where otherIdx != sIdx && spaces[otherIdx].activeTabID == id {
                    spaces[otherIdx].activeTabID = nil
                }
                mutate(&tab, &spaces[sIdx])
                movingTabs.append(tab)
            } else if let srcIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == id }) {
                if let origTarget = originalTargetIdx, srcIdx < origTarget {
                    movingBeforeTargetCount += 1
                }
                var tab = spaces[sIdx].tabs[srcIdx]
                mutate(&tab, &spaces[sIdx])
                movingTabs.append(tab)
            }
        }
        guard !movingTabs.isEmpty else { return }

        spaces[sIdx].tabs.removeAll { seen.contains($0.id) }

        if let effectiveTargetID,
           let targetIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == effectiveTargetID }) {
            let insertIdx = (movingBeforeTargetCount == uniqueIDs.count) ? targetIdx + 1 : targetIdx
            let clamped = min(insertIdx, spaces[sIdx].tabs.count)
            spaces[sIdx].tabs.insert(contentsOf: movingTabs, at: clamped)
        } else {
            spaces[sIdx].tabs.append(contentsOf: movingTabs)
        }
        for moved in movingTabs {
            triggerTabPulse(moved.id)
        }
        scheduleSave()
    }

    public func moveTabsToFavorites(_ tabIDs: [UUID], before targetTabID: UUID? = nil) {
        let (uniqueIDs, seen) = deduplicatedTabIDs(tabIDs)
        guard !uniqueIDs.isEmpty else { return }

        let effectiveTargetID = targetTabID.flatMap { seen.contains($0) ? nil : $0 }
        let originalTargetIdx = effectiveTargetID.flatMap { tid in
            sharedFavorites.firstIndex(where: { $0.id == tid })
        }

        var movingBeforeTargetCount = 0
        var movingTabs: [BrowserTab] = []

        for id in uniqueIDs {
            var extracted: BrowserTab?
            if let fIdx = sharedFavorites.firstIndex(where: { $0.id == id }) {
                if let origTarget = originalTargetIdx, fIdx < origTarget {
                    movingBeforeTargetCount += 1
                }
                extracted = sharedFavorites[fIdx]
            } else {
                for sIdx in spaces.indices {
                    if let srcIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == id }) {
                        extracted = spaces[sIdx].tabs.remove(at: srcIdx)
                        break
                    }
                }
            }
            guard var tab = extracted else { continue }
            applyFavoriteMetadata(to: &tab)
            movingTabs.append(tab)
        }
        guard !movingTabs.isEmpty else { return }

        sharedFavorites.removeAll { seen.contains($0.id) }

        if let effectiveTargetID,
           let targetIdx = sharedFavorites.firstIndex(where: { $0.id == effectiveTargetID }) {
            let insertIdx = (movingBeforeTargetCount == uniqueIDs.count) ? targetIdx + 1 : targetIdx
            let clamped = min(insertIdx, sharedFavorites.count)
            sharedFavorites.insert(contentsOf: movingTabs, at: clamped)
        } else {
            sharedFavorites.append(contentsOf: movingTabs)
        }
        for moved in movingTabs {
            triggerTabPulse(moved.id)
        }
        scheduleSave()
    }

    public func moveTabsToPinned(_ tabIDs: [UUID], folderID: UUID?, before targetTabID: UUID? = nil) {
        relocateTabsInActiveSpace(tabIDs, before: targetTabID) { tab, space in
            self.applyPinnedMetadata(to: &tab, folderID: folderID, in: &space)
        }
    }

    public func moveTabsToToday(_ tabIDs: [UUID], before targetTabID: UUID? = nil) {
        relocateTabsInActiveSpace(tabIDs, before: targetTabID) { tab, _ in
            self.applyTodayMetadata(to: &tab)
        }
    }

    public func reorderOrMoveTabs(_ sourceTabIDs: [UUID], onto targetTabID: UUID) {
        guard !sourceTabIDs.isEmpty else { return }
        if sourceTabIDs.count == 1 && sourceTabIDs[0] == targetTabID { return }
        if sharedFavorites.contains(where: { $0.id == targetTabID }) {
            moveTabsToFavorites(sourceTabIDs, before: targetTabID)
            return
        }
        let sIdx = activeSpaceIndex
        guard let target = spaces[sIdx].tabs.first(where: { $0.id == targetTabID }) else { return }

        if target.isPinned {
            moveTabsToPinned(sourceTabIDs, folderID: target.folderID, before: targetTabID)
        } else {
            moveTabsToToday(sourceTabIDs, before: targetTabID)
        }
    }

    // MARK: - Exact Drop-Target Placement (#69, #73)

    public enum SidebarTabDropTarget: Equatable, Sendable {
        case favorites(index: Int)
        case pinned(folderID: UUID?, index: Int)
        case today(index: Int)
    }

    /// Moves `tabIDs` (in the provided order) to the exact section and index shown by the
    /// live sidebar drag preview, preserving custom titles and pinned metadata appropriately.
    public func placeTabs(_ tabIDs: [UUID], at target: SidebarTabDropTarget) {
        let (uniqueIDs, seen) = deduplicatedTabIDs(tabIDs)
        guard !uniqueIDs.isEmpty else { return }

        let sIdx = activeSpaceIndex
        var extracted: [UUID: BrowserTab] = [:]

        for id in uniqueIDs {
            if let fIdx = sharedFavorites.firstIndex(where: { $0.id == id }) {
                extracted[id] = sharedFavorites[fIdx]
            } else {
                for spaceIdx in spaces.indices {
                    if let tIdx = spaces[spaceIdx].tabs.firstIndex(where: { $0.id == id }) {
                        extracted[id] = spaces[spaceIdx].tabs[tIdx]
                        break
                    }
                }
            }
        }

        var movingTabs: [BrowserTab] = uniqueIDs.compactMap { extracted[$0] }
        guard !movingTabs.isEmpty else { return }

        sharedFavorites.removeAll { seen.contains($0.id) }
        for spaceIdx in spaces.indices {
            spaces[spaceIdx].tabs.removeAll { seen.contains($0.id) }
            if spaceIdx != sIdx, let otherActive = spaces[spaceIdx].activeTabID, seen.contains(otherActive) {
                if case .favorites = target {
                    // Keep activeTabID pointing to shared grid tile when promoted to Grid
                } else {
                    spaces[spaceIdx].activeTabID = nil
                }
            }
        }
        for id in seen {
            prewarmingFavoriteTabIDs.remove(id)
            if case .favorites = target {
                // グリッド内並べ替えでは凍結状態を維持
            } else {
                warmFrozenTabIDs.remove(id)
            }
        }

        switch target {
        case .favorites(let rawIndex):
            for i in movingTabs.indices {
                applyFavoriteMetadata(to: &movingTabs[i])
            }
            let clamped = min(max(0, rawIndex), sharedFavorites.count)
            sharedFavorites.insert(contentsOf: movingTabs, at: clamped)

        case .pinned(let folderID, let rawIndex):
            for i in movingTabs.indices {
                applyPinnedMetadata(to: &movingTabs[i], folderID: folderID, in: &spaces[sIdx])
            }
            insertTabs(movingTabs, intoSpaceAt: sIdx, sectionIndex: rawIndex) { tab in
                tab.isPinned && !tab.isFavorite && tab.folderID == folderID
            }

        case .today(let rawIndex):
            for i in movingTabs.indices {
                applyTodayMetadata(to: &movingTabs[i])
            }
            insertTabs(movingTabs, intoSpaceAt: sIdx, sectionIndex: rawIndex) { tab in
                !tab.isPinned && !tab.isFavorite
            }
        }
        for moved in movingTabs {
            triggerTabPulse(moved.id)
        }
        scheduleSave()
    }

    private func insertTabs(
        _ movingTabs: [BrowserTab],
        intoSpaceAt sIdx: Int,
        sectionIndex rawIndex: Int,
        matching predicate: (BrowserTab) -> Bool
    ) {
        let matchingPositions = spaces[sIdx].tabs.indices.filter { predicate(spaces[sIdx].tabs[$0]) }
        let clamped = min(max(0, rawIndex), matchingPositions.count)
        let insertAt: Int
        if matchingPositions.isEmpty {
            insertAt = spaces[sIdx].tabs.count
        } else if clamped < matchingPositions.count {
            insertAt = matchingPositions[clamped]
        } else {
            insertAt = matchingPositions[matchingPositions.count - 1] + 1
        }
        spaces[sIdx].tabs.insert(contentsOf: movingTabs, at: min(insertAt, spaces[sIdx].tabs.count))
    }
}
