import Foundation
import SwiftUI

extension BrowserStore {
    // MARK: - Computed Properties

    public var activeSpaces: [Space] {
        spaces.filter { !$0.isArchived }
    }

    public var archivedSpaces: [Space] {
        spaces.filter { $0.isArchived }
    }

    public var activeSpaceIndex: Int {
        if let idx = spaces.firstIndex(where: { $0.id == activeSpaceID && !$0.isArchived }) {
            return idx
        }
        return spaces.firstIndex(where: { !$0.isArchived }) ?? 0
    }

    public var activeSpace: Space {
        get { spaces[activeSpaceIndex] }
        set { spaces[activeSpaceIndex] = newValue }
    }

    /// 選択中のタブの ID。題名や URL の変化では知らせない。
    public var activeTabID: UUID? { chrome.activeTabID }

    /// タブを除いたスペースの一覧。名前や色だけを見る画面は、こちらを読む。
    internal var spaceOutlines: [Space] { chrome.spaces }

    internal var activeSpaceOutlines: [Space] { chrome.spaces.filter { !$0.isArchived } }

    internal var activeSpaceOutline: Space {
        let outlines = chrome.spaces
        return outlines.first { $0.id == activeSpaceID && !$0.isArchived }
            ?? outlines.first { !$0.isArchived } ?? outlines[0]
    }

    internal func syncChromeState() {
        guard !spaces.isEmpty else { return }
        chrome.update(spaces: spaces, activeSpace: activeSpace, activeTab: activeTab, split: resolvedActiveSplit)
    }

    public var activeTab: BrowserTab? {
        guard let activeTabID = activeSpace.activeTabID else {
            return nil
        }
        if let favorite = sharedFavorites.first(where: { $0.id == activeTabID }) {
            return favorite
        }
        return activeSpace.tabs.first(where: { $0.id == activeTabID })
    }

    /// Location of a tab inside either `sharedFavorites` or a specific Space's `tabs`.
    internal enum TabLocation: Equatable {
        case favorite(Int)
        case space(spaceIndex: Int, tabIndex: Int)
    }

    internal func locateTab(_ tabID: UUID) -> TabLocation? {
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            return .favorite(fIdx)
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                return .space(spaceIndex: sIdx, tabIndex: tIdx)
            }
        }
        return nil
    }

    /// Mutates the tab identified by `tabID` regardless of whether it lives in `sharedFavorites`
    /// or inside a Space's `tabs`, returning the owning space ID (or `activeSpaceID` for shared favorites).
    @discardableResult
    internal func mutateTab<Result>(
        _ tabID: UUID,
        _ body: (inout BrowserTab, UUID) -> Result
    ) -> Result? {
        guard let location = locateTab(tabID) else { return nil }
        switch location {
        case .favorite(let fIdx):
            return body(&sharedFavorites[fIdx], activeSpaceID)
        case .space(let sIdx, let tIdx):
            let spaceID = spaces[sIdx].id
            return body(&spaces[sIdx].tabs[tIdx], spaceID)
        }
    }

    /// Looks up a tab across the shared Favorites grid and all Spaces.
    public func tab(withID tabID: UUID) -> BrowserTab? {
        guard let location = locateTab(tabID) else { return nil }
        switch location {
        case .favorite(let fIdx):
            return sharedFavorites[fIdx]
        case .space(let sIdx, let tIdx):
            return spaces[sIdx].tabs[tIdx]
        }
    }

    /// Flattened visual order for the given Space (shared Favorites grid first, followed by
    /// the Space's pinned tabs/folders and Today tabs) for Cmd+1…9 and Cmd+Opt+Up/Down.
    public func orderedVisibleTabs(in space: Space) -> [BrowserTab] {
        var result: [BrowserTab] = []
        result.append(contentsOf: sharedFavorites)
        let spaceTabs = space.orderedVisibleTabs
        if result.isEmpty {
            return spaceTabs
        }
        let favIDs = Set(result.map(\.id))
        result.append(contentsOf: spaceTabs.filter { !favIDs.contains($0.id) })
        return result
    }

    /// Pure side-effect-free lookup for SwiftUI `View.body` rendering (never mutates `@Observable` state
    /// or creates a `WKWebView` while `SwiftUI.Update` holds its graph lock).
    public var loadedActiveManagedTab: ManagedWebTab? {
        guard let id = activeTabID, isTabLoaded(id) else { return nil }
        return managedTabs[id]
    }

    /// The tab whose WebView should actually be on screen. When the active tab's WebView
    /// has not settled its first load yet (e.g. a favorite tile being opened, which creates
    /// a fresh WKWebView), the previously displayed tab stays on screen instead of exposing
    /// the unpainted WebView's blank chrome-colored background — the same "hold the previous
    /// frame until the new page paints" behavior as Arc and Zen. Pure side-effect-free
    /// lookup, safe for `View.body` rendering like `loadedActiveManagedTab`; a stale
    /// `heldDisplayTabID` is harmless because the held tab is validated against
    /// `loadedTabIDs` on every read.
    public var displayedManagedTab: ManagedWebTab? {
        guard let activeID = activeTabID else { return nil }
        if contentReadyTabIDs.contains(activeID) {
            return loadedActiveManagedTab
        }
        if let heldID = heldDisplayTabID, heldID != activeID, heldID != video.tabID,
           isTabLoaded(heldID), let held = managedTabs[heldID] {
            return held
        }
        // The active tab's WebView has not painted its first frame and
        // there is no previous tab to hold (the launch state, where the
        // command bar opens over an empty canvas, is exactly this).
        // Showing the fresh WebView here would flash its unpainted
        // background until the first load settles, so display nothing
        // and let the canvas placeholder (space theme) show instead.
        return nil
    }

    /// Loaded tabs that are currently warming in-window behind the visible canvas (e.g. the
    /// active tab while Display Hold keeps the previous tab or space backdrop on top, plus any
    /// Favorite grid tabs currently prewarming). Keeping them attached to `OpaqueWebHostNSView`
    /// at full viewport size ensures WebKit runs their initial load at foreground priority with
    /// real viewport dimensions instead of stalling under `window == nil` / `frame == .zero` /
    /// `inactiveSchedulingPolicy == .suspend`.
    public var warmingManagedTabs: [ManagedWebTab] {
        let displayedID = displayedManagedTab?.tabID
        var result: [ManagedWebTab] = []
        var seen: Set<UUID> = []

        let split = activeSplit
        if split == nil, let active = loadedActiveManagedTab, active.tabID != displayedID {
            result.append(active)
            seen.insert(active.tabID)
        }

        if !warmup.prewarmingTabIDs.isEmpty {
            for tab in sharedFavorites {
                guard warmup.prewarmingTabIDs.contains(tab.id),
                      tab.id != displayedID, tab.id != video.tabID, split?.contains(tab.id) != true,
                      !seen.contains(tab.id),
                      loadedTabIDs.contains(tab.id),
                      let managed = managedTabs[tab.id] else {
                    continue
                }
                result.append(managed)
                seen.insert(tab.id)
            }
        }
        return result
    }

    /// Imperative accessor that ensures the active tab's `ManagedWebTab` is instantiated.
    public var activeManagedTab: ManagedWebTab? {
        guard let tab = activeTab else { return nil }
        return ensureManagedTab(for: tab, in: activeSpace)
    }

    /// Called from lifecycle hooks (`onAppear` / `onChange`) outside `View.body` to instantiate the active tab's WebView.
    public func ensureActiveTabLoaded() {
        guard let tab = activeTab else { return }
        _ = ensureManagedTab(for: tab, in: activeSpace)
        if contentReadyTabIDs.contains(tab.id) {
            heldDisplayTabID = tab.id
        } else {
            scheduleDisplayHoldFallbackIfNeeded(for: tab.id)
        }
        if let partner = activeSplit?.partner(of: tab.id), !loadedTabIDs.contains(partner) {
            wakeSplitPartner(partner)
        }
    }

    /// Schedules a bounded fallback release for Display Hold so a slow SPA or stalled subresource
    /// can never trap the active tab behind the placeholder/previous tab indefinitely.
    internal func scheduleDisplayHoldFallbackIfNeeded(for tabID: UUID) {
        guard !contentReadyTabIDs.contains(tabID),
              tabActivity[tabID].displayHoldTask == nil else {
            return
        }
        let timeout = displayHoldFallbackTimeout
        tabActivity[tabID].displayHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            self.tabActivity[tabID].displayHoldTask = nil
            guard self.loadedTabIDs.contains(tabID), !self.contentReadyTabIDs.contains(tabID) else { return }
            if self.isTabVisible(tabID) {
                self.markTabContentReady(tabID)
            }
        }
    }

    /// Called when WebKit commits a navigation response. Pulses the tab for user-visible
    /// transitions, including background favorite prewarms (#184), and reveals Display Hold after a short grace.
    internal func handleTabDidCommitNavigation(tabID: UUID) {
        vault.dismissWebAuthnPrompt(forTab: tabID)
        pulses.trigger(tabID, coalesceInterval: .milliseconds(300))
        guard !contentReadyTabIDs.contains(tabID) else { return }
        tabActivity[tabID].displayHoldTask?.cancel()
        tabActivity[tabID].displayHoldTask = nil
        let grace = displayHoldCommitGrace
        tabActivity[tabID].displayHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.tabActivity[tabID].displayHoldTask = nil
            guard self.loadedTabIDs.contains(tabID) else { return }
            self.markTabContentReady(tabID)
        }
    }

    /// Records that a tab's WebView now has content to show (its first load committed/painted,
    /// finished, or failed, so the unpainted pre-load background is gone). If the tab is the
    /// active one it also becomes the held display tab, which ends any display hold in its favor.
    internal func markTabContentReady(_ tabID: UUID) {
        tabActivity[tabID].displayHoldTask?.cancel()
        tabActivity[tabID].displayHoldTask = nil
        contentReadyTabIDs.insert(tabID)
        if tabID == activeTab?.id {
            heldDisplayTabID = tabID
        }
    }

    internal func handleTabDidFailLoad(tabID: UUID) {
        markTabContentReady(tabID)
    }

    public var activeURL: URL? {
        if let id = activeTabID, isTabLoaded(id), let url = managedTabs[id]?.runtime.url {
            return url
        }
        return chrome.activeTabURLString.flatMap(URL.init(string:))
    }

    public var activeHost: String? {
        URLResolver.host(for: activeURL)
    }

    public var activeURLString: String {
        activeURL?.absoluteString ?? chrome.activeTabURLString ?? ""
    }

    public var activeDRMService: DRMServiceMatch? {
        guard let match = MediaCompatibility.detectDRMService(for: activeURL) else { return nil }
        if dismissedDRMDomains.contains(match.domain) {
            return nil
        }
        return match
    }

    public func runtimeState(for tabID: UUID) -> TabRuntimeState? {
        guard isTabLoaded(tabID) else { return nil }
        return managedTabs[tabID]?.runtime
    }

    public func isTabLoaded(_ tabID: UUID) -> Bool {
        tabStatuses[tabID].isLoaded
    }
}
