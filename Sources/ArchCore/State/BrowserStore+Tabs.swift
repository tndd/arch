import AppKit
import Foundation
import SwiftUI

// MARK: - タブを開く・選ぶ・固定する

extension BrowserStore {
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
        pulses.trigger(tab.id)
        scheduleSave()
        return tab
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
            if find.isPresented {
                find.resetMatches()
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

        if video.tabID == tabID { video.end() }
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
        warmup.release(tabID)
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
            video.end()
            video.tabID = tabID
            video.isMinimized = UserDefaults.standard.object(forKey: "autoMiniPlayer") as? Bool == false
            video.control(.watch)
            video.schedulePanel(for: tabID)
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
                    pulses.trigger(tabID)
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

    /// ストック / タイルの URL を今のページに差し替える。元の値を上書きするので、トーストから戻せる (#214)。
    public func setCurrentPageAsPinnedURL(tabID: UUID) {
        guard let before = tab(withID: tabID), before.canResetToPinnedURL else { return }
        mutateTab(tabID) { tab, _ in tab.adoptCurrentPageAsPinnedHome() }
        let adoptedURL = before.urlString
        pulses.trigger(tabID)
        scheduleSave()
        showToast(
            L10n.string(before.isFavorite ? "toast.updatedTileURL" : "toast.updatedStockURL"),
            actionTitle: L10n.tr("元に戻す")
        ) { [weak self] in
            guard let self else { return }
            self.mutateTab(tabID) { tab, _ in
                // 解除や再登録を挟んだ後は、古い値を書き戻さない。
                guard tab.pinnedURLString == adoptedURL else { return }
                tab.pinnedURLString = before.pinnedURLString
                tab.pinnedTitle = before.pinnedTitle
                tab.pinnedFaviconURLString = before.pinnedFaviconURLString
            }
            self.scheduleSave()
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
        pulses.trigger(tabID, coalesceInterval: .milliseconds(300))
        scheduleSave()
        showToast(L10n.string(isFavorite ? "toast.returnedToTile" : "toast.returnedToStock"))
    }
}
