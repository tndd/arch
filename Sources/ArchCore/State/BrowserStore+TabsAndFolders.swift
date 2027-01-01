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
        folderID: UUID? = nil,
        sessionProfileID: UUID? = nil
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
            folderID: isFavorite ? nil : folderID,
            sessionProfileID: sessionProfileID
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
            let visible = visibleTabIDs
            if let previousActiveTabID, previousActiveTabID != tab.id {
                suspendBackgroundedTab(previousActiveTabID, at: Date())
            }
            spaces[sIdx].activeTabID = tab.id
            activeSpaceID = targetSpaceID
            settleVisibleTabs(since: visible, alreadyHandled: previousActiveTabID)
            if let previousActiveTabID, previousActiveTabID != tab.id {
                logBehavior("tabHidden", tabID: previousActiveTabID, spaceID: previousSpaceID)
            }
            logBehavior("tabShown", tabID: tab.id, spaceID: targetSpaceID, url: tab.urlString, title: tab.title)
        }
        triggerTabPulse(tab.id)
        scheduleSave()
        return tab
    }

    public func navigateActiveTab(to input: String) {
        guard let url = URLResolver.resolve(input) else { return }
        dismissTransientPopovers()
        if let currentTab = activeTab {
            tabActivity[currentTab.id].pendingNavigation = ("typed", Date())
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

    /// Accepts external URLs delivered by macOS (default browser `http`/`https` links or local
    /// HTML `file://` documents) and opens them as new Flow tabs in the active Space (#78).
    /// Dismisses the launch Command Bar so cold-launched external links land directly on the page.
    @discardableResult
    public func openExternalURLs(_ urls: [URL]) -> [BrowserTab] {
        let supported = urls.filter { Self.isSupportedExternalURL($0) }
        guard !supported.isEmpty else { return [] }

        isCommandBarPresented = false
        dismissTransientPopovers()

        var opened: [BrowserTab] = []
        for (idx, url) in supported.enumerated() {
            let isLast = (idx == supported.count - 1)
            let tab = openTab(
                url: url,
                inSpaceID: activeSpaceID,
                activate: isLast,
                isPinned: false,
                isFavorite: false
            )
            opened.append(tab)
        }
        if openMainWindowCount > 0 {
            ensureActiveTabLoaded()
        }
        return opened
    }

    @discardableResult
    public func openExternalURL(_ url: URL) -> BrowserTab? {
        openExternalURLs([url]).first
    }

    public static func isSupportedExternalURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https":
            return url.host != nil && !(url.host?.isEmpty ?? true)
        case "file":
            return true
        default:
            return false
        }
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

        let visible = visibleTabIDs
        // 分割の反対側へ移るだけなら、いままでのタブも画面に残る。
        let keepsPrevious = previousActiveTabID.map { spaces[sIdx].split?.partner(of: $0) == tabID && targetID == previousSpaceID } ?? false
        if let previousActiveTabID, previousActiveTabID != tabID, !keepsPrevious {
            suspendBackgroundedTab(previousActiveTabID, at: now)
        }

        if backgroundVideoID == tabID { endBackgroundVideo() }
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
        warmFrozenTabIDs.remove(tabID)
        if hoveredFavoriteTabID == tabID {
            hoverPrewarmTask?.cancel()
            hoverPrewarmTask = nil
            hoveredFavoriteTabID = nil
        }
        if let selectedTab, managedTabs[tabID] == nil {
            _ = ensureManagedTab(for: selectedTab, in: spaces[sIdx])
        }
        managedTabs[tabID]?.markActivatedByUser()
        if contentReadyTabIDs.contains(tabID) {
            heldDisplayTabID = tabID
        } else {
            scheduleDisplayHoldFallbackIfNeeded(for: tabID)
        }

        // Order matters: initiate page resume first so deferred media un-suspension flushes cleanly on resume
        tabActivity[tabID].isSilentlyBackgrounded = false
        tabActivity[tabID].isAnimationFrozen = false
        managedTabs[tabID]?.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
        managedTabs[tabID]?.setMediaPlaybackSuspended(false)
        settleVisibleTabs(since: visible, alreadyHandled: previousActiveTabID)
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
            triggerTabPulse(id)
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
            triggerTabPulse(id)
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
        let targetSpaceID = inSpaceID ?? activeSpaceID
        if targetSpaceID == activeSpaceID,
           activeTab?.id == tabID,
           let tab = tab(withID: tabID),
           tab.isFavorite,
           tab.canResetToPinnedURL {
            resetTabToPinnedURL(tabID: tabID)
            return
        }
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
        // leaves `isSilentlyBackgrounded` so state applied under the exemption is never
        // mistaken for a completed silent backgrounding; the silent branch records that the
        // full backgrounding writes have been applied.
        let audible = isAudibleTab(tabID, now: date)
        if audible, managedTabs[tabID]?.runtime.isPlayingVideo == true {
            endBackgroundVideo()
            backgroundVideoID = tabID
            videoMinimized = UserDefaults.standard.object(forKey: "autoMiniPlayer") as? Bool == false
            controlBackgroundVideo(.watch)
            scheduleVideoPanel(for: tabID)
        }
        if audible {
            tabActivity[tabID].isSilentlyBackgrounded = false
        } else {
            if powerSettings.pauseMediaInBackgroundTabs {
                managedTabs[tabID]?.setMediaPlaybackSuspended(true)
            }
            tabActivity[tabID].isSilentlyBackgrounded = true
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
        triggerTabPulse(tabID)
        showToast(L10n.string("toast.returnedToStock"))
        scheduleSave()
    }

    /// Permanently removes a tab (including pinned/favorite tabs) from the sidebar.
    public func deleteTab(_ tabID: UUID, recordForReopen: Bool = true) {
        guard let location = locateTab(tabID), let closing = tab(withID: tabID) else { return }
        let wasActive = (activeTab?.id == tabID)
        if wasActive {
            dismissTransientPopovers()
        }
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
    private func neighborTabID(of tabID: UUID, inSpaceAt sIdx: Int) -> UUID? {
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
        for id in unique {
            deleteTab(id)
        }
        clearTabSelection()
        if removed.count > 1 {
            showUndoToast(L10n.tr("\(removed.count) 個のタブを削除しました"), restoring: removed)
        }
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

    // MARK: - Per-Tab Isolated Sessions (#92)

    public func sessionProfile(for tab: BrowserTab) -> TabSessionProfile? {
        guard let id = tab.sessionProfileID else { return nil }
        return sessionProfiles.first(where: { $0.id == id })
    }

    @discardableResult
    public func createSessionProfile(name: String? = nil, color: RGBAColor? = nil) -> TabSessionProfile {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty ? L10n.tr("セッション \(sessionProfiles.count + 1)") : trimmed
        let resolvedColor = color ?? TabSessionProfile.presetColors[sessionProfiles.count % TabSessionProfile.presetColors.count]
        let profile = TabSessionProfile(name: resolvedName, color: resolvedColor)
        sessionProfiles.append(profile)
        scheduleSave()
        return profile
    }

    public func setTabSessionProfile(_ tabID: UUID, profileID: UUID?) {
        let didChange = mutateTab(tabID) { tab, _ -> Bool in
            guard tab.sessionProfileID != profileID else { return false }
            tab.sessionProfileID = profileID
            return true
        } ?? false
        guard didChange else { return }

        // WKWebsiteDataStore is immutable on an existing WKWebView, so recreate it cleanly.
        let wasLoaded = loadedTabIDs.contains(tabID)
        let isCurrentlyActive = (activeTab?.id == tabID)
        if wasLoaded {
            unloadWebView(for: tabID, reason: "sessionChanged")
        }
        if isCurrentlyActive {
            ensureActiveTabLoaded()
        }
        let label = profileID.flatMap { id in sessionProfiles.first(where: { $0.id == id })?.name } ?? L10n.tr("スペース既定")
        triggerTabPulse(tabID)
        showToast(L10n.tr("セッションを変更: \(label)"))
        scheduleSave()
    }

    public func setTabsSessionProfile(_ tabIDs: [UUID], profileID: UUID?) {
        for id in orderedTabIDs(from: Set(tabIDs)) {
            setTabSessionProfile(id, profileID: profileID)
        }
    }

    @discardableResult
    public func duplicateTabInNewSession(_ tabID: UUID) -> BrowserTab? {
        guard let source = tab(withID: tabID), let url = source.url else { return nil }
        let profile = createSessionProfile()
        let spaceID = spaceID(ofTab: tabID) ?? activeSpaceID
        let created = openTab(
            url: url,
            inSpaceID: spaceID,
            activate: true,
            isPinned: false,
            isFavorite: false,
            sessionProfileID: profile.id
        )
        showToast(L10n.tr("\(profile.name) で開きました"))
        return created
    }

    public func deleteSessionProfile(id: UUID) {
        sessionProfiles.removeAll { $0.id == id }
        var affectedActive = false
        for fIdx in sharedFavorites.indices where sharedFavorites[fIdx].sessionProfileID == id {
            let tabID = sharedFavorites[fIdx].id
            sharedFavorites[fIdx].sessionProfileID = nil
            if loadedTabIDs.contains(tabID) { unloadWebView(for: tabID, reason: "sessionDeleted") }
            if activeTab?.id == tabID { affectedActive = true }
        }
        for sIdx in spaces.indices {
            for tIdx in spaces[sIdx].tabs.indices where spaces[sIdx].tabs[tIdx].sessionProfileID == id {
                let tabID = spaces[sIdx].tabs[tIdx].id
                spaces[sIdx].tabs[tIdx].sessionProfileID = nil
                if loadedTabIDs.contains(tabID) { unloadWebView(for: tabID, reason: "sessionDeleted") }
                if activeTab?.id == tabID { affectedActive = true }
            }
        }
        if affectedActive {
            ensureActiveTabLoaded()
        }
        scheduleWebsiteDataRemoval(id)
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
            showToast(updated.isPinned
                ? L10n.format("toast.addedToStock", activeSpace.name)
                : L10n.string("toast.movedBackToFlow"))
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
                    triggerTabPulse(tabID)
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
        var isFavorite = false
        let homeURL: URL? = mutateTab(tabID) { tab, _ in
            guard let url = tab.homeURL else { return nil }
            isFavorite = tab.isFavorite
            tab.resetToPinnedHome()
            return url
        } ?? nil
        guard let homeURL else { return }
        if activeTab?.id == tabID {
            dismissTransientPopovers()
        }
        suspendedPages.remove(tabID)
        managedTabs[tabID]?.load(url: homeURL)
        triggerTabPulse(tabID, coalesceInterval: .milliseconds(300))
        scheduleSave()
        showToast(L10n.string(isFavorite ? "toast.returnedToTile" : "toast.returnedToStock"))
    }

    private func clearTabTranslation(for id: UUID) {
        translator.statuses.removeValue(forKey: id)
        translator.detectedLanguages.removeValue(forKey: id)
        translator.cancel(forTab: id)
    }

    internal func releaseClosedTab(_ id: UUID, reason: String) {
        unloadWebView(for: id, reason: reason)
        clearTabPulseState(for: id)
        clearTabTranslation(for: id)
    }

    public func clearTodayTabs() {
        let sIdx = activeSpaceIndex
        let owningSpaceID = spaces[sIdx].id
        let todaySnapshot = spaces[sIdx].todayTabs
        let toRemove = todaySnapshot.map(\.id)
        guard !toRemove.isEmpty else { return }
        let removed = removalSnapshot(of: toRemove)
        let removesActive = spaces[sIdx].activeTabID.map(toRemove.contains) ?? false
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
        spaces[sIdx].tabs.removeAll { !$0.isPinned && !$0.isFavorite }
        // 消したタブを見ていたときだけ移る。タイルや固定タブの表示中はそのまま残す。
        if removesActive {
            spaces[sIdx].activeTabID = spaces[sIdx].tabs.first?.id
            presentActiveTab()
        }
        pruneSelectedTabIDs()
        scheduleSave()
        showUndoToast(L10n.string("toast.clearedFlowTabs"), restoring: removed)
    }

    // MARK: - Navigation & DRM Handoff

    public func goBack() {
        if let id = activeTab?.id, activeManagedTab?.webView.canGoBack == true {
            tabActivity[id].pendingNavigation = ("back", Date())
        }
        activeManagedTab?.goBack()
    }

    public func goForward() {
        if let id = activeTab?.id, activeManagedTab?.webView.canGoForward == true {
            tabActivity[id].pendingNavigation = ("forward", Date())
        }
        activeManagedTab?.goForward()
    }

    /// Always reloads the active tab (used by `⌘R` / `⌘⇧R`, #81).
    public func reloadActiveTab(ignoringCache: Bool = false) {
        guard let managed = activeManagedTab else { return }
        if let id = activeTab?.id {
            tabActivity[id].pendingNavigation = ("reload", Date())
            triggerTabPulse(id, coalesceInterval: .milliseconds(300))
        }
        managed.reload(ignoringCache: ignoringCache)
    }

    public func reloadOrStop() {
        guard let managed = activeManagedTab else { return }
        if managed.runtime.isLoading {
            tabActivity[managed.tabID].pendingNavigation = nil
            managed.stopLoading()
        } else {
            reloadActiveTab()
        }
    }

    public func copyCurrentURL() {
        let urlStr = activeURLString
        guard !urlStr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlStr, forType: .string)
        showToast(L10n.string("toast.copiedURL"))
    }

    public func openCurrentInSafari() {
        guard let url = activeURL else { return }
        if MediaCompatibility.openInSafari(url) {
            showToast(L10n.string("toast.openedInSafari"))
        }
    }

    public func openCurrentInChromium() {
        guard let url = activeURL else { return }
        let label = MediaCompatibility.installedChromeName() ?? "external browser"
        if MediaCompatibility.openInChromiumOrFallback(url) {
            showToast(L10n.tr("\(label) で開きました"))
        }
    }

    public func dismissDRMBannerForCurrentSite() {
        if let domain = activeDRMService?.domain {
            dismissedDRMDomains.insert(domain)
        }
    }
}
