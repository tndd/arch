import AppKit
import Foundation
import SwiftUI

extension BrowserStore {
    // MARK: - Tab Management (Arc-style Pinned / Favorites / Folders / Today)

    @discardableResult
    public func openTab(
        url: URL,
        inSpaceID: UUID? = nil,
        activate: Bool = true,
        isPinned: Bool = false,
        isFavorite: Bool = false,
        folderID: UUID? = nil
    ) -> BrowserTab {
        let targetSpaceID = inSpaceID ?? activeSpaceID
        guard let sIdx = spaces.firstIndex(where: { $0.id == targetSpaceID }) else {
            return BrowserTab(urlString: url.absoluteString)
        }

        let pinnedFlag = isFavorite ? false : (isPinned || (folderID != nil))
        let tab = BrowserTab(
            title: URLResolver.host(for: url) ?? url.absoluteString,
            urlString: url.absoluteString,
            pinnedURLString: (pinnedFlag || isFavorite) ? url.absoluteString : nil,
            isPinned: pinnedFlag,
            isFavorite: isFavorite,
            folderID: isFavorite ? nil : folderID
        )
        // A new tab enters at the top of its own section (shared Favorites, its folder,
        // top-level Pinned, or Today), so it appears at the top of the sidebar
        // list rather than the bottom. Existing tabs keep their relative order.
        if tab.isFavorite {
            sharedFavorites.insert(tab, at: 0)
        } else {
            let insertIndex = spaces[sIdx].tabs.firstIndex(where: { existing in
                if let folderID = tab.folderID {
                    return existing.isPinned && !existing.isFavorite && existing.folderID == folderID
                }
                if tab.isPinned {
                    return existing.isPinned && !existing.isFavorite && existing.folderID == nil
                }
                return !existing.isPinned && !existing.isFavorite
            })
            if let insertIndex {
                spaces[sIdx].tabs.insert(tab, at: insertIndex)
            } else {
                spaces[sIdx].tabs.append(tab)
            }
        }
        logBehavior("tabOpened", tabID: tab.id, spaceID: targetSpaceID, url: tab.urlString, title: tab.title, detail: activate ? "active" : "background")
        if let folderID, let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == folderID }) {
            spaces[sIdx].folders[fIdx].isExpanded = true
        }
        if activate {
            dismissTransientPopovers()
            let previousActiveTabID = activeTab?.id
            let previousSpaceID = activeSpaceID
            if let previousActiveTabID, previousActiveTabID != tab.id {
                suspendBackgroundedTab(previousActiveTabID, at: Date())
            }
            spaces[sIdx].activeTabID = tab.id
            activeSpaceID = targetSpaceID
            if let previousActiveTabID, previousActiveTabID != tab.id {
                logBehavior("tabHidden", tabID: previousActiveTabID, spaceID: previousSpaceID)
            }
            logBehavior("tabShown", tabID: tab.id, spaceID: targetSpaceID, url: tab.urlString, title: tab.title)
        }
        scheduleSave()
        return tab
    }

    public func navigateActiveTab(to input: String) {
        guard let url = URLResolver.resolve(input) else { return }
        dismissTransientPopovers()
        if let currentTab = activeTab {
            pendingNavigationKindByTabID[currentTab.id] = ("typed", Date())
            let managed = ensureManagedTab(for: currentTab, in: activeSpace)
            managed.load(url: url)
            updateTabMetadata(tabID: currentTab.id, title: nil, urlString: url.absoluteString)
        } else {
            openTab(url: url, activate: true)
        }
    }

    public func openInputInNewTab(_ input: String, folderID: UUID? = nil) {
        guard let url = URLResolver.resolve(input) else { return }
        openTab(url: url, activate: true, isPinned: folderID != nil, folderID: folderID)
    }

    public func selectTab(_ tabID: UUID, inSpaceID: UUID? = nil) {
        let targetID = inSpaceID ?? activeSpaceID
        guard let sIdx = spaces.firstIndex(where: { $0.id == targetID }) else { return }
        let previousActiveTabID = activeTab?.id
        let previousSpaceID = activeSpaceID
        let now = Date()

        if previousSpaceID != targetID {
            clearTabSelection()
        }
        selectionAnchorTabID = tabID

        if previousActiveTabID != tabID || activeSpaceID != targetID {
            dismissTransientPopovers()
            if isFindBarPresented {
                resetFindMatchCountsForContextChange()
            }
        }
        if isCommandBarPresented {
            isCommandBarPresented = false
        }

        if let previousActiveTabID, previousActiveTabID != tabID {
            suspendBackgroundedTab(previousActiveTabID, at: now)
        }

        activeSpaceID = targetID
        spaces[sIdx].activeTabID = tabID
        var selectedTab: BrowserTab?
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            sharedFavorites[fIdx].lastAccessedAt = now
            selectedTab = sharedFavorites[fIdx]
        } else if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
            spaces[sIdx].tabs[tIdx].lastAccessedAt = now
            selectedTab = spaces[sIdx].tabs[tIdx]
        }
        if previousActiveTabID != tabID {
            if let previousActiveTabID {
                logBehavior("tabHidden", tabID: previousActiveTabID, spaceID: previousSpaceID)
            }
            let tab = tabForLog(tabID)
            logBehavior("tabShown", tabID: tabID, spaceID: targetID, url: tab?.urlString, title: tab?.title)
        }

        // Start loading immediately on tab selection instead of waiting for the next SwiftUI
        // `.onChange` layout pass, and hand off any in-flight favorite prewarm seamlessly.
        prewarmingFavoriteTabIDs.remove(tabID)
        if let selectedTab, managedTabs[tabID] == nil {
            _ = ensureManagedTab(for: selectedTab, in: spaces[sIdx])
        }
        if contentReadyTabIDs.contains(tabID) {
            heldDisplayTabID = tabID
        } else {
            scheduleDisplayHoldFallbackIfNeeded(for: tabID)
        }

        // Order matters: initiate page resume first so deferred media un-suspension flushes cleanly on resume
        silentBackgroundedTabIDs.remove(tabID)
        stagedAnimationFrozenTabIDs.remove(tabID)
        managedTabs[tabID]?.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
        managedTabs[tabID]?.setMediaPlaybackSuspended(false)
        scheduleSave()
    }

    // MARK: - Multi-Selection (Shift Range / Cmd Toggle, #73)

    public func clearTabSelection() {
        if !selectedTabIDs.isEmpty {
            selectedTabIDs.removeAll()
        }
    }

    // MARK: - Inline Tab Rename (#74)

    public func presentRenameTab(tabID: UUID) {
        guard tab(withID: tabID) != nil else { return }
        inlineRenamingFolderID = nil
        inlineRenamingTabID = tabID
    }

    public func renameTab(id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated = mutateTab(id) { tab, _ -> Bool in
            guard tab.customTitle != trimmed else { return false }
            tab.customTitle = trimmed
            return true
        } ?? false
        if updated {
            scheduleSave()
        }
    }

    public func clearCustomTabTitle(id: UUID) {
        let updated = mutateTab(id) { tab, _ -> Bool in
            guard tab.customTitle != nil else { return false }
            tab.customTitle = nil
            return true
        } ?? false
        if updated {
            scheduleSave()
        }
    }

    public func commitInlineTabRename(tabID: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            renameTab(id: tabID, title: trimmed)
        }
        if inlineRenamingTabID == tabID {
            inlineRenamingTabID = nil
        }
    }

    public func cancelInlineTabRename(tabID: UUID) {
        if inlineRenamingTabID == tabID {
            inlineRenamingTabID = nil
        }
    }

    public func isTabMultiSelected(_ tabID: UUID) -> Bool {
        selectedTabIDs.count > 1 && selectedTabIDs.contains(tabID)
    }

    /// Handles a sidebar tab or tile click with macOS selection modifiers:
    /// - Shift: contiguous range selection from `selectionAnchorTabID` (or `activeTab`)
    /// - Command: toggle membership in `selectedTabIDs`
    /// - Plain click: clear multi-selection and open the clicked tab immediately
    public func handleTabClick(_ tabID: UUID, modifiers: NSEvent.ModifierFlags = [], inSpaceID: UUID? = nil) {
        if isCommandBarPresented {
            isCommandBarPresented = false
        }
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) {
            selectTabRange(to: tabID)
            return
        }
        if flags.contains(.command) {
            toggleTabSelection(tabID)
            return
        }
        clearTabSelection()
        selectionAnchorTabID = tabID
        selectTab(tabID, inSpaceID: inSpaceID)
    }

    public func selectTabRange(to targetTabID: UUID) {
        let ordered = orderedVisibleTabs(in: activeSpace)
        let orderedIDs = ordered.map(\.id)
        guard let targetIdx = orderedIDs.firstIndex(of: targetTabID) else { return }

        let anchorID: UUID = {
            if let anchor = selectionAnchorTabID, orderedIDs.contains(anchor) {
                return anchor
            }
            if let active = activeTab?.id, orderedIDs.contains(active) {
                return active
            }
            return targetTabID
        }()
        guard let anchorIdx = orderedIDs.firstIndex(of: anchorID) else { return }

        let low = min(anchorIdx, targetIdx)
        let high = max(anchorIdx, targetIdx)
        selectedTabIDs = Set(orderedIDs[low...high])
        selectionAnchorTabID = anchorID
    }

    public func toggleTabSelection(_ tabID: UUID) {
        guard tab(withID: tabID) != nil else { return }
        if selectedTabIDs.isEmpty, let currentActive = activeTab?.id, currentActive != tabID {
            selectedTabIDs.insert(currentActive)
        }
        if selectedTabIDs.contains(tabID) {
            selectedTabIDs.remove(tabID)
        } else {
            selectedTabIDs.insert(tabID)
        }
        selectionAnchorTabID = tabID
    }

    /// Returns the tab IDs targeted by dragging or context-menu actions on `clickedTabID`,
    /// ordered to match the sidebar's visible order.
    public func effectiveActionTabIDs(for clickedTabID: UUID) -> [UUID] {
        guard selectedTabIDs.count > 1, selectedTabIDs.contains(clickedTabID) else {
            return [clickedTabID]
        }
        return orderedTabIDs(from: selectedTabIDs)
    }

    internal func orderedTabIDs(from idSet: Set<UUID>) -> [UUID] {
        guard !idSet.isEmpty else { return [] }
        var result: [UUID] = []
        var seen: Set<UUID> = []

        for tab in orderedVisibleTabs(in: activeSpace) where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        // Preserve any selected IDs that are currently hidden inside collapsed folders.
        for tab in sharedFavorites where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        for tab in activeSpace.tabs where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        return result
    }

    internal func pruneSelectedTabIDs() {
        if let renaming = inlineRenamingTabID, tab(withID: renaming) == nil {
            inlineRenamingTabID = nil
        }
        guard !selectedTabIDs.isEmpty else { return }
        var valid = Set(sharedFavorites.map(\.id))
        valid.formUnion(activeSpace.tabs.map(\.id))
        selectedTabIDs.formIntersection(valid)
        if let anchor = selectionAnchorTabID, !valid.contains(anchor) {
            selectionAnchorTabID = activeTab?.id
        }
    }

    internal func suspendBackgroundedTab(_ tabID: UUID, at date: Date) {
        touchLastAccessed(tabID: tabID, at: date)
        // Pause media BEFORE entering `_suspendPage:` so WebKit accepts the media call cleanly while still awake.
        // An audible tab (playing now, or within the grace period) is exempt from media
        // suspension: background YouTube/music must keep playing. The audible branch also
        // leaves `silentBackgroundedTabIDs` so state applied under the exemption is never
        // mistaken for a completed silent backgrounding; the silent branch records that the
        // full backgrounding writes have been applied.
        let audible = isAudibleTab(tabID, now: date)
        if audible {
            silentBackgroundedTabIDs.remove(tabID)
        } else {
            if powerSettings.pauseMediaInBackgroundTabs {
                managedTabs[tabID]?.setMediaPlaybackSuspended(true)
            }
            silentBackgroundedTabIDs.insert(tabID)
        }
        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: audible ? "backgroundedAudibleExempt" : "backgrounded")
        // Pass the grace-aware judgment down so Deep Page Suspend inside WebKitSPI applies
        // the same exemption instead of re-deciding on an instant `_isPlayingAudio` snapshot.
        managedTabs[tabID]?.setBackgroundPowerState(
            true,
            settings: effectiveExperimentalSettings,
            isAudible: audible,
            deepSuspendGrace: deepSuspendGraceDelay
        )
    }

    public func selectTabAtIndex(_ oneBasedIndex: Int) {
        let ordered = orderedVisibleTabs(in: activeSpace)
        guard oneBasedIndex >= 1, oneBasedIndex <= ordered.count else { return }
        selectTab(ordered[oneBasedIndex - 1].id)
    }

    public func selectRelativeTab(offset: Int) {
        let ordered = orderedVisibleTabs(in: activeSpace)
        guard !ordered.isEmpty else { return }
        if let activeID = activeTab?.id, let idx = ordered.firstIndex(where: { $0.id == activeID }) {
            let nextIdx = (idx + offset + ordered.count) % ordered.count
            selectTab(ordered[nextIdx].id)
        } else {
            selectTab(ordered[0].id)
        }
    }

    private func selectFallbackActiveTab(inSpaceAt sIdx: Int, excluding tabID: UUID) {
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
        guard let location = locateTab(tabID) else { return }

        switch location {
        case .favorite(let fIdx):
            let tab = sharedFavorites[fIdx]
            if activeTab?.id == tabID {
                dismissTransientPopovers()
            }
            logBehavior("tabSlept", tabID: tabID, spaceID: activeSpaceID, url: tab.urlString, title: tab.title, detail: "pinnedOrFavorite")
            unloadWebView(for: tabID, reason: "closeOrSleepPinned")
            tabTranslationStates.removeValue(forKey: tabID)
            tabDetectedLanguages.removeValue(forKey: tabID)
            sharedFavorites[fIdx].resetToPinnedHome()

            var activeSpaceChanged = false
            for sIdx in spaces.indices where spaces[sIdx].activeTabID == tabID {
                selectFallbackActiveTab(inSpaceAt: sIdx, excluding: tabID)
                if spaces[sIdx].id == activeSpaceID {
                    activeSpaceChanged = true
                }
            }
            if activeSpaceChanged {
                resumeActiveTabIfNeeded()
            }
            showToast("Returned to Stock URL")
            scheduleSave()

        case .space(let sIdx, let tIdx):
            let tab = spaces[sIdx].tabs[tIdx]
            guard tab.isPinned || tab.isFavorite else {
                deleteTab(tabID)
                return
            }
            if spaces[sIdx].activeTabID == tabID {
                dismissTransientPopovers()
            }
            logBehavior("tabSlept", tabID: tabID, spaceID: spaces[sIdx].id, url: tab.urlString, title: tab.title, detail: "pinnedOrFavorite")
            unloadWebView(for: tabID, reason: "closeOrSleepPinned")
            tabTranslationStates.removeValue(forKey: tabID)
            tabDetectedLanguages.removeValue(forKey: tabID)
            spaces[sIdx].tabs[tIdx].resetToPinnedHome()
            if spaces[sIdx].activeTabID == tabID {
                selectFallbackActiveTab(inSpaceAt: sIdx, excluding: tabID)
                resumeActiveTabIfNeeded()
            }
            showToast("Returned to Stock URL")
            scheduleSave()
        }
    }

    /// Permanently removes a tab (including pinned/favorite tabs) from the sidebar.
    public func deleteTab(_ tabID: UUID) {
        guard let location = locateTab(tabID) else { return }

        switch location {
        case .favorite(let fIdx):
            let wasActive = (activeTab?.id == tabID)
            if wasActive {
                dismissTransientPopovers()
            }
            let closingTab = sharedFavorites[fIdx]
            logBehavior("tabClosed", tabID: tabID, spaceID: activeSpaceID, url: closingTab.urlString, title: closingTab.title)
            sharedFavorites.remove(at: fIdx)
            unloadWebView(for: tabID, reason: "tabDeleted")
            tabTranslationStates.removeValue(forKey: tabID)
            tabDetectedLanguages.removeValue(forKey: tabID)

            for sIdx in spaces.indices where spaces[sIdx].activeTabID == tabID {
                spaces[sIdx].activeTabID = orderedVisibleTabs(in: spaces[sIdx]).first?.id
            }
            if wasActive {
                resumeActiveTabIfNeeded()
            }
            pruneSelectedTabIDs()
            scheduleSave()

        case .space(let sIdx, let tIdx):
            let wasActive = (spaces[sIdx].activeTabID == tabID)
            if wasActive {
                dismissTransientPopovers()
            }
            let closingTab = spaces[sIdx].tabs[tIdx]
            logBehavior("tabClosed", tabID: tabID, spaceID: spaces[sIdx].id, url: closingTab.urlString, title: closingTab.title)
            spaces[sIdx].tabs.remove(at: tIdx)
            unloadWebView(for: tabID, reason: "tabDeleted")
            tabTranslationStates.removeValue(forKey: tabID)
            tabDetectedLanguages.removeValue(forKey: tabID)

            if wasActive {
                if spaces[sIdx].tabs.isEmpty {
                    spaces[sIdx].activeTabID = sharedFavorites.first?.id
                } else {
                    let nextIdx = min(tIdx, spaces[sIdx].tabs.count - 1)
                    spaces[sIdx].activeTabID = spaces[sIdx].tabs[nextIdx].id
                }
                resumeActiveTabIfNeeded()
            }
            pruneSelectedTabIDs()
            scheduleSave()
        }
    }

    public func deleteTabs(_ tabIDs: [UUID]) {
        let unique = orderedTabIDs(from: Set(tabIDs))
        for id in unique {
            deleteTab(id)
        }
        clearTabSelection()
    }

    public func togglePinTabs(_ tabIDs: [UUID], pin: Bool) {
        let unique = orderedTabIDs(from: Set(tabIDs))
        guard !unique.isEmpty else { return }
        if pin {
            moveTabsToPinned(unique, folderID: nil, before: nil)
        } else {
            moveTabsToToday(unique, before: nil)
        }
    }

    public func toggleFavoriteTabs(_ tabIDs: [UUID], favorite: Bool) {
        let unique = orderedTabIDs(from: Set(tabIDs))
        guard !unique.isEmpty else { return }
        if favorite {
            moveTabsToFavorites(unique, before: nil)
        } else {
            moveTabsToToday(unique, before: nil)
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

    /// Arc-style Cmd+D: pins the active Today tab into the Space's Pinned section (or unpins it back to Today).
    public func togglePinActiveTab() {
        guard let tab = activeTab else { return }
        togglePin(tabID: tab.id)
        if let updated = activeSpace.tabs.first(where: { $0.id == tab.id }) {
            showToast(updated.isPinned ? "Added to Stock (\(activeSpace.name))" : "Moved back to Flow")
        }
    }

    public func togglePin(tabID: UUID) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            if sharedFavorites.contains(where: { $0.id == tabID }) {
                moveTabToPinned(tabID, folderID: nil, before: nil)
                return
            }
            for sIdx in spaces.indices {
                if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                    let newPinned = !spaces[sIdx].tabs[tIdx].isPinned
                    spaces[sIdx].tabs[tIdx].isPinned = newPinned
                    if newPinned {
                        spaces[sIdx].tabs[tIdx].isFavorite = false
                        spaces[sIdx].tabs[tIdx].pinnedURLString = spaces[sIdx].tabs[tIdx].urlString
                        spaces[sIdx].tabs[tIdx].pinnedTitle = spaces[sIdx].tabs[tIdx].title
                        spaces[sIdx].tabs[tIdx].pinnedFaviconURLString = spaces[sIdx].tabs[tIdx].faviconURLString
                    } else {
                        spaces[sIdx].tabs[tIdx].folderID = nil
                        spaces[sIdx].tabs[tIdx].pinnedURLString = nil
                        spaces[sIdx].tabs[tIdx].pinnedTitle = nil
                        spaces[sIdx].tabs[tIdx].pinnedFaviconURLString = nil
                    }
                    scheduleSave()
                    return
                }
            }
        }
    }

    public func toggleFavorite(tabID: UUID) {
        if sharedFavorites.contains(where: { $0.id == tabID }) {
            moveTabToToday(tabID, before: nil)
        } else {
            moveTabToFavorites(tabID, before: nil)
        }
    }

    public func resetTabToPinnedURL(tabID: UUID) {
        let homeURL: URL? = mutateTab(tabID) { tab, _ in
            guard let url = tab.homeURL else { return nil }
            tab.resetToPinnedHome()
            return url
        } ?? nil
        guard let homeURL else { return }
        if activeTab?.id == tabID {
            dismissTransientPopovers()
        }
        managedTabs[tabID]?.load(url: homeURL)
        scheduleSave()
        showToast("Returned to Stock URL")
    }

    public func moveTab(_ tabID: UUID, toFolderID folderID: UUID?) {
        moveTabToPinned(tabID, folderID: folderID, before: nil)
    }

    /// Unified tab relocation & index-adjusted insertion helper for moving tabs into or
    /// within the active Space's Pinned / Folder / Today sections (including demoting a tab
    /// out of `sharedFavorites`).
    private func relocateTabInActiveSpace(
        _ tabID: UUID,
        before targetTabID: UUID?,
        mutate: (inout BrowserTab, inout Space) -> Void
    ) {
        let sIdx = activeSpaceIndex
        var tab: BrowserTab
        var movingForward = false

        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            tab = sharedFavorites.remove(at: fIdx)
            prewarmingFavoriteTabIDs.remove(tabID)
            // Clear stale activeTabID references in other Spaces that were viewing this shared favorite.
            for otherIdx in spaces.indices where otherIdx != sIdx && spaces[otherIdx].activeTabID == tabID {
                spaces[otherIdx].activeTabID = nil
            }
        } else if let srcIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
            let originalTargetIdx = targetTabID.flatMap { id in spaces[sIdx].tabs.firstIndex(where: { $0.id == id }) }
            movingForward = originalTargetIdx.map { srcIdx < $0 } ?? false
            tab = spaces[sIdx].tabs.remove(at: srcIdx)
        } else {
            return
        }

        mutate(&tab, &spaces[sIdx])

        if let targetTabID,
           targetTabID != tabID,
           let targetIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == targetTabID }) {
            let insertIdx = movingForward ? targetIdx + 1 : targetIdx
            spaces[sIdx].tabs.insert(tab, at: min(insertIdx, spaces[sIdx].tabs.count))
        } else {
            spaces[sIdx].tabs.append(tab)
        }
        scheduleSave()
    }

    /// Moves a tab into the cross-Space shared Favorites grid (or reorders within it),
    /// optionally placing it at the position of `targetTabID`.
    public func moveTabToFavorites(_ tabID: UUID, before targetTabID: UUID? = nil) {
        var tab: BrowserTab
        var movingForward = false

        if let srcFavIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            let originalTargetIdx = targetTabID.flatMap { id in sharedFavorites.firstIndex(where: { $0.id == id }) }
            movingForward = originalTargetIdx.map { srcFavIdx < $0 } ?? false
            tab = sharedFavorites.remove(at: srcFavIdx)
        } else {
            var extracted: BrowserTab?
            for sIdx in spaces.indices {
                if let srcIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                    extracted = spaces[sIdx].tabs.remove(at: srcIdx)
                    break
                }
            }
            guard let found = extracted else { return }
            tab = found
        }

        tab.isFavorite = true
        tab.isPinned = false
        tab.folderID = nil
        if tab.pinnedURLString == nil {
            tab.pinnedURLString = tab.urlString
            tab.pinnedTitle = tab.title
            tab.pinnedFaviconURLString = tab.faviconURLString
        }

        if let targetTabID,
           targetTabID != tabID,
           let targetIdx = sharedFavorites.firstIndex(where: { $0.id == targetTabID }) {
            let insertIdx = movingForward ? targetIdx + 1 : targetIdx
            sharedFavorites.insert(tab, at: min(insertIdx, sharedFavorites.count))
        } else {
            sharedFavorites.append(tab)
        }
        scheduleSave()
    }

    /// Moves a tab into Pinned (or a specific folder) in the active Space, optionally placing it at `targetTabID`.
    public func moveTabToPinned(_ tabID: UUID, folderID: UUID?, before targetTabID: UUID? = nil) {
        relocateTabInActiveSpace(tabID, before: targetTabID) { tab, space in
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
    }

    /// Moves a tab into Today (unpinned) in the active Space, optionally placing it at `targetTabID`.
    public func moveTabToToday(_ tabID: UUID, before targetTabID: UUID? = nil) {
        relocateTabInActiveSpace(tabID, before: targetTabID) { tab, _ in
            tab.isPinned = false
            tab.isFavorite = false
            tab.folderID = nil
            tab.pinnedURLString = nil
            tab.pinnedTitle = nil
            tab.pinnedFaviconURLString = nil
        }
    }

    /// Drops `sourceTabID` onto `targetTabID`, matching the target's section (shared Favorites / Pinned / Folder / Today)
    /// and reordering seamlessly just like Arc.
    public func reorderOrMoveTab(_ sourceTabID: UUID, onto targetTabID: UUID) {
        guard sourceTabID != targetTabID else { return }
        if sharedFavorites.contains(where: { $0.id == targetTabID }) {
            moveTabToFavorites(sourceTabID, before: targetTabID)
            return
        }
        let sIdx = activeSpaceIndex
        guard let target = spaces[sIdx].tabs.first(where: { $0.id == targetTabID }) else { return }

        if target.isPinned {
            moveTabToPinned(sourceTabID, folderID: target.folderID, before: targetTabID)
        } else {
            moveTabToToday(sourceTabID, before: targetTabID)
        }
    }

    // MARK: - Bulk Tab Relocation (#73)

    private func relocateTabsInActiveSpace(
        _ tabIDs: [UUID],
        before targetTabID: UUID?,
        mutate: (inout BrowserTab, inout Space) -> Void
    ) {
        let sIdx = activeSpaceIndex
        var uniqueIDs: [UUID] = []
        var seen: Set<UUID> = []
        for id in tabIDs where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard !uniqueIDs.isEmpty else { return }

        if uniqueIDs.count == 1 {
            relocateTabInActiveSpace(uniqueIDs[0], before: targetTabID, mutate: mutate)
            return
        }

        let targetWasInBatch = targetTabID.map { seen.contains($0) } ?? false
        let effectiveTargetID = targetWasInBatch ? nil : targetTabID
        let originalTargetIdx = effectiveTargetID.flatMap { tid in
            spaces[sIdx].tabs.firstIndex(where: { $0.id == tid })
        }

        var movingBeforeTargetCount = 0
        var movingTabs: [BrowserTab] = []

        for id in uniqueIDs {
            if let fIdx = sharedFavorites.firstIndex(where: { $0.id == id }) {
                var tab = sharedFavorites.remove(at: fIdx)
                prewarmingFavoriteTabIDs.remove(id)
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
        scheduleSave()
    }

    public func moveTabsToFavorites(_ tabIDs: [UUID], before targetTabID: UUID? = nil) {
        var uniqueIDs: [UUID] = []
        var seen: Set<UUID> = []
        for id in tabIDs where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard !uniqueIDs.isEmpty else { return }

        if uniqueIDs.count == 1 {
            moveTabToFavorites(uniqueIDs[0], before: targetTabID)
            return
        }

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
            tab.isFavorite = true
            tab.isPinned = false
            tab.folderID = nil
            if tab.pinnedURLString == nil {
                tab.pinnedURLString = tab.urlString
                tab.pinnedTitle = tab.title
                tab.pinnedFaviconURLString = tab.faviconURLString
            }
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
        scheduleSave()
    }

    public func moveTabsToPinned(_ tabIDs: [UUID], folderID: UUID?, before targetTabID: UUID? = nil) {
        relocateTabsInActiveSpace(tabIDs, before: targetTabID) { tab, space in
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
    }

    public func moveTabsToToday(_ tabIDs: [UUID], before targetTabID: UUID? = nil) {
        relocateTabsInActiveSpace(tabIDs, before: targetTabID) { tab, _ in
            tab.isPinned = false
            tab.isFavorite = false
            tab.folderID = nil
            tab.pinnedURLString = nil
            tab.pinnedTitle = nil
            tab.pinnedFaviconURLString = nil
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
        var uniqueIDs: [UUID] = []
        var seen: Set<UUID> = []
        for id in tabIDs where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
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
        }

        switch target {
        case .favorites(let rawIndex):
            for i in movingTabs.indices {
                movingTabs[i].isFavorite = true
                movingTabs[i].isPinned = false
                movingTabs[i].folderID = nil
                if movingTabs[i].pinnedURLString == nil {
                    movingTabs[i].pinnedURLString = movingTabs[i].urlString
                    movingTabs[i].pinnedTitle = movingTabs[i].title
                    movingTabs[i].pinnedFaviconURLString = movingTabs[i].faviconURLString
                }
            }
            let clamped = min(max(0, rawIndex), sharedFavorites.count)
            sharedFavorites.insert(contentsOf: movingTabs, at: clamped)

        case .pinned(let folderID, let rawIndex):
            for i in movingTabs.indices {
                movingTabs[i].isPinned = true
                movingTabs[i].isFavorite = false
                movingTabs[i].folderID = folderID
                if movingTabs[i].pinnedURLString == nil {
                    movingTabs[i].pinnedURLString = movingTabs[i].urlString
                    movingTabs[i].pinnedTitle = movingTabs[i].title
                    movingTabs[i].pinnedFaviconURLString = movingTabs[i].faviconURLString
                }
            }
            if let folderID, let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == folderID }) {
                spaces[sIdx].folders[fIdx].isExpanded = true
            }
            insertTabs(movingTabs, intoSpaceAt: sIdx, sectionIndex: rawIndex) { tab in
                tab.isPinned && !tab.isFavorite && tab.folderID == folderID
            }

        case .today(let rawIndex):
            for i in movingTabs.indices {
                movingTabs[i].isPinned = false
                movingTabs[i].isFavorite = false
                movingTabs[i].folderID = nil
                movingTabs[i].pinnedURLString = nil
                movingTabs[i].pinnedTitle = nil
                movingTabs[i].pinnedFaviconURLString = nil
            }
            insertTabs(movingTabs, intoSpaceAt: sIdx, sectionIndex: rawIndex) { tab in
                !tab.isPinned && !tab.isFavorite
            }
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

    public func clearTodayTabs() {
        let sIdx = activeSpaceIndex
        let toRemove = spaces[sIdx].todayTabs.map(\.id)
        if let activeID = spaces[sIdx].activeTabID, toRemove.contains(activeID) {
            dismissTransientPopovers()
        }
        for id in toRemove {
            let tab = tabForLog(id)
            logBehavior("tabClosed", tabID: id, spaceID: spaces[sIdx].id, url: tab?.urlString, title: tab?.title, detail: "clearToday")
            unloadWebView(for: id, reason: "clearToday")
            tabTranslationStates.removeValue(forKey: id)
            tabDetectedLanguages.removeValue(forKey: id)
        }
        spaces[sIdx].tabs.removeAll { !$0.isPinned && !$0.isFavorite }
        if let activeID = spaces[sIdx].activeTabID,
           !spaces[sIdx].tabs.contains(where: { $0.id == activeID }) {
            spaces[sIdx].activeTabID = spaces[sIdx].tabs.first?.id
            resumeActiveTabIfNeeded()
        }
        pruneSelectedTabIDs()
        scheduleSave()
        showToast("Cleared Flow tabs")
    }

    // MARK: - Folder Management

    public func reorderFolder(_ sourceFolderID: UUID, onto targetFolderID: UUID) {
        guard sourceFolderID != targetFolderID else { return }
        let sIdx = activeSpaceIndex
        guard let originalTargetIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == targetFolderID }) else { return }
        let targetParentID = spaces[sIdx].folders[originalTargetIdx].parentFolderID
        if isFolder(targetFolderID, descendantOf: sourceFolderID, in: spaces[sIdx].folders) {
            return
        }
        guard let srcIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == sourceFolderID }) else { return }
        let movingForward = srcIdx < originalTargetIdx

        var folder = spaces[sIdx].folders.remove(at: srcIdx)
        folder.parentFolderID = targetParentID

        guard let targetIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == targetFolderID }) else {
            spaces[sIdx].folders.append(folder)
            scheduleSave()
            return
        }
        let insertIdx = movingForward ? targetIdx + 1 : targetIdx
        spaces[sIdx].folders.insert(folder, at: min(insertIdx, spaces[sIdx].folders.count))
        scheduleSave()
    }

    public func moveFolder(_ sourceFolderID: UUID, intoParent parentFolderID: UUID?) {
        guard sourceFolderID != parentFolderID else { return }
        let sIdx = activeSpaceIndex
        if let parentFolderID,
           isFolder(parentFolderID, descendantOf: sourceFolderID, in: spaces[sIdx].folders) {
            return
        }
        guard let srcIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == sourceFolderID }) else { return }
        spaces[sIdx].folders[srcIdx].parentFolderID = parentFolderID
        if let parentFolderID, let pIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == parentFolderID }) {
            spaces[sIdx].folders[pIdx].isExpanded = true
        }
        scheduleSave()
    }

    private func isFolder(_ candidateID: UUID, descendantOf ancestorID: UUID, in folders: [TabFolder]) -> Bool {
        var cursor: UUID? = candidateID
        var visited = Set<UUID>()
        while let current = cursor {
            if current == ancestorID { return true }
            if !visited.insert(current).inserted { break }
            cursor = folders.first(where: { $0.id == current })?.parentFolderID
        }
        return false
    }

    @discardableResult
    public func createFolder(name: String, parentFolderID: UUID? = nil, iconName: String = "folder") -> TabFolder {
        let sIdx = activeSpaceIndex
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = TabFolder(
            name: trimmed.isEmpty ? "New Folder" : trimmed,
            iconName: iconName,
            isExpanded: true,
            parentFolderID: parentFolderID
        )
        spaces[sIdx].folders.append(folder)
        if let parentFolderID, let pIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == parentFolderID }) {
            spaces[sIdx].folders[pIdx].isExpanded = true
        }
        scheduleSave()
        return folder
    }

    public func renameFolder(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sIdx = activeSpaceIndex
        if let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == id }) {
            spaces[sIdx].folders[fIdx].name = trimmed
            scheduleSave()
        }
    }

    public func toggleFolderExpanded(id: UUID) {
        let sIdx = activeSpaceIndex
        if let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == id }) {
            spaces[sIdx].folders[fIdx].isExpanded.toggle()
            scheduleSave()
        }
    }

    public func deleteFolder(id: UUID) {
        let sIdx = activeSpaceIndex
        let parentID = spaces[sIdx].folders.first(where: { $0.id == id })?.parentFolderID
        for tIdx in spaces[sIdx].tabs.indices where spaces[sIdx].tabs[tIdx].folderID == id {
            spaces[sIdx].tabs[tIdx].folderID = parentID
        }
        for fIdx in spaces[sIdx].folders.indices where spaces[sIdx].folders[fIdx].parentFolderID == id {
            spaces[sIdx].folders[fIdx].parentFolderID = parentID
        }
        spaces[sIdx].folders.removeAll { $0.id == id }
        scheduleSave()
    }

    public func presentNewFolderSheet(parentFolderID: UUID? = nil) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            let folder = createFolder(name: "Untitled", parentFolderID: parentFolderID)
            inlineRenamingFolderID = folder.id
        }
    }

    public func presentRenameFolderSheet(folderID: UUID) {
        inlineRenamingFolderID = folderID
    }

    public func commitInlineFolderRename(folderID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            renameFolder(id: folderID, name: trimmed)
        }
        if inlineRenamingFolderID == folderID {
            inlineRenamingFolderID = nil
        }
    }

    public func cancelInlineFolderRename(folderID: UUID) {
        if inlineRenamingFolderID == folderID {
            inlineRenamingFolderID = nil
        }
    }

    // MARK: - Navigation & DRM Handoff

    public func goBack() {
        if let id = activeTab?.id {
            pendingNavigationKindByTabID[id] = ("back", Date())
        }
        activeManagedTab?.goBack()
    }

    public func goForward() {
        if let id = activeTab?.id {
            pendingNavigationKindByTabID[id] = ("forward", Date())
        }
        activeManagedTab?.goForward()
    }

    public func reloadOrStop() {
        guard let managed = activeManagedTab else { return }
        if managed.runtime.isLoading {
            managed.stopLoading()
        } else {
            if let id = activeTab?.id {
                pendingNavigationKindByTabID[id] = ("reload", Date())
            }
            managed.reload()
        }
    }

    public func copyCurrentURL() {
        let urlStr = activeURLString
        guard !urlStr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlStr, forType: .string)
        showToast("Copied URL")
    }

    public func openCurrentInSafari() {
        guard let url = activeURL else { return }
        if MediaCompatibility.openInSafari(url) {
            showToast("Opened in Safari")
        }
    }

    public func openCurrentInChromium() {
        guard let url = activeURL else { return }
        let label = MediaCompatibility.installedChromeName() ?? "external browser"
        if MediaCompatibility.openInChromiumOrFallback(url) {
            showToast("Opened in \(label)")
        }
    }

    public func dismissDRMBannerForCurrentSite() {
        if let domain = activeDRMService?.domain {
            dismissedDRMDomains.insert(domain)
        }
    }
}
