import Foundation
@preconcurrency import WebKit

extension BrowserStore {
    // MARK: - Browsing History

    public var activeHistory: [HistoryEntry] {
        history.filter { !$0.isArchived }
    }

    public var archivedHistory: [HistoryEntry] {
        history
            .filter(\.isArchived)
            .sorted { ($0.archivedAt ?? $0.visitedAt) > ($1.archivedAt ?? $1.visitedAt) }
    }

    public var archivedHistoryCount: Int {
        history.reduce(into: 0) { count, entry in
            if entry.isArchived { count += 1 }
        }
    }

    /// 履歴ドロワーの初回・再展開を 0ms にするための軽量データキャッシュ (#157)。
    internal func cachedHistoryTimeline(for tab: HistoryPanelSubTab) -> CachedHistoryTimeline {
        let key = HistorySourceKey(revision: historyRevision, tab: tab, spaces: spaces)
        if let cached = historyTimelineCache, cached.key == key {
            return cached
        }
        let entries = (tab == .history) ? history : archivedHistory
        let index = HistoryTimelineBuilder.prepare(entries: entries, spaces: spaces)
        let defaultResult = index.result(query: "", filter: .all, bundle: true, expanded: [])
        let archivedCount = entries.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
        let built = CachedHistoryTimeline(
            key: key,
            index: index,
            defaultResult: defaultResult,
            archivedCount: archivedCount
        )
        historyTimelineCache = built
        return built
    }

    /// 起動後アイドル時に履歴タイムラインキャッシュと直近 Favicon のディスク先読みをバックグラウンド実行する。
    /// View 常駐やネットワーク通信を伴わないため、待機電力ゼロで初回 Cmd+Y ディレイを解消する (#157)。
    internal func prewarmHistoryTimelineCache() {
        let key = HistorySourceKey(revision: historyRevision, tab: .history, spaces: spaces)
        if historyTimelineCache?.key == key { return }
        let entriesSnapshot = history
        let spacesSnapshot = spaces
        Task { [weak self] in
            let built = await Task.detached(priority: .utility) { () -> (CachedHistoryTimeline, [String]) in
                let index = HistoryTimelineBuilder.prepare(entries: entriesSnapshot, spaces: spacesSnapshot)
                let defaultResult = index.result(query: "", filter: .all, bundle: true, expanded: [])
                let archivedCount = entriesSnapshot.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
                let cached = CachedHistoryTimeline(
                    key: key,
                    index: index,
                    defaultResult: defaultResult,
                    archivedCount: archivedCount
                )
                // 直近履歴の上位 24 ユニークドメインをディスク先読み対象として抽出
                var hosts: [String] = []
                hosts.reserveCapacity(24)
                var seen = Set<String>()
                for item in index.items {
                    guard let host = item.host, !host.isEmpty else { continue }
                    if seen.insert(host).inserted {
                        hosts.append(host)
                        if hosts.count >= 24 { break }
                    }
                }
                return (cached, hosts)
            }.value

            guard let self else { return }
            let currentKey = HistorySourceKey(revision: self.historyRevision, tab: .history, spaces: self.spaces)
            if currentKey == built.0.key {
                self.historyTimelineCache = built.0
            }
            if !built.1.isEmpty {
                await FaviconCache.shared.warmMemoryCacheFromDisk(forHosts: built.1, isDarkBackground: false)
            }
        }
    }

    public func recordHistory(title: String, urlString: String, spaceID: UUID? = nil) {
        guard urlString.hasPrefix("http://") || urlString.hasPrefix("https://") else { return }

        // If the most recent active (non-archived) entry has the exact same URL within the last 2 minutes,
        // update its title in place without touching archived bookmarks.
        if let firstIdx = history.firstIndex(where: { !$0.isArchived }),
           history[firstIdx].urlString == urlString,
           Date().timeIntervalSince(history[firstIdx].visitedAt) < 120 {
            if !title.isEmpty && history[firstIdx].title != title {
                history[firstIdx].title = title
                historyRevision += 1
                scheduleHistorySave()
            }
            return
        }

        let entry = HistoryEntry(
            title: title,
            urlString: urlString,
            visitedAt: Date(),
            spaceID: spaceID ?? activeSpaceID
        )
        history.insert(entry, at: 0)

        // Cap non-archived history at 2,000 entries while preserving archived entries.
        var activeCount = 0
        history.removeAll { item in
            if item.isArchived { return false }
            activeCount += 1
            return activeCount > 2000
        }
        historyRevision += 1
        scheduleHistorySave()
    }

    public func toggleArchiveHistoryEntry(_ id: UUID) {
        guard let idx = history.firstIndex(where: { $0.id == id }) else { return }
        if history[idx].isArchived {
            unarchiveHistoryEntry(id)
        } else {
            archiveHistoryEntry(id)
        }
    }

    public func archiveHistoryEntry(_ id: UUID) {
        guard let idx = history.firstIndex(where: { $0.id == id }), !history[idx].isArchived else { return }
        history[idx].isArchived = true
        history[idx].archivedAt = Date()
        historyRevision += 1
        scheduleHistorySave()
        showToast("アーカイブにマークしました", actionTitle: "元に戻す") { [weak self] in
            self?.unarchiveHistoryEntry(id)
        }
    }

    public func archiveHistoryEntries(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let now = Date()
        var changed = 0
        for idx in history.indices where ids.contains(history[idx].id) && !history[idx].isArchived {
            history[idx].isArchived = true
            history[idx].archivedAt = now
            changed += 1
        }
        guard changed > 0 else { return }
        historyRevision += 1
        scheduleHistorySave()
        showToast("\(changed) 件をアーカイブに追加しました")
    }

    public func unarchiveHistoryEntry(_ id: UUID) {
        unarchiveHistoryEntries([id])
    }

    public func unarchiveHistoryEntries(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for idx in history.indices where history[idx].isArchived && ids.contains(history[idx].id) {
            history[idx].isArchived = false
            history[idx].archivedAt = nil
            changed = true
        }
        guard changed else { return }
        historyRevision += 1
        scheduleHistorySave()
    }

    public func deleteHistoryEntry(_ id: UUID) {
        let before = history.count
        history.removeAll { $0.id == id }
        guard history.count != before else { return }
        historyRevision += 1
        scheduleHistorySave()
    }

    public func deleteHistoryEntries(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let before = history.count
        history.removeAll { ids.contains($0.id) }
        let removed = before - history.count
        guard removed > 0 else { return }
        historyRevision += 1
        scheduleHistorySave()
        showToast("\(removed) 件の履歴を削除しました")
    }

    public func clearHistory(includeArchived: Bool = false) {
        if includeArchived {
            history.removeAll()
        } else {
            history.removeAll { !$0.isArchived }
        }
        historyRevision += 1
        scheduleHistorySave()
        showToast("履歴を消去しました")
    }

    public func clearArchivedHistory() {
        let before = history.count
        history.removeAll { $0.isArchived }
        guard history.count != before else { return }
        historyRevision += 1
        scheduleHistorySave()
        showToast("アーカイブを消去しました")
    }

    public func toggleHistoryDrawer() {
        dismissTransientPopovers()
        if isHistoryDrawerPresented && activeLibrarySection == .history {
            isHistoryDrawerPresented = false
        } else {
            activeLibrarySection = .history
            isHistoryDrawerPresented = true
        }
    }

    public func toggleLibraryDrawer(section: LibrarySection? = nil) {
        dismissTransientPopovers()
        if let section {
            if isHistoryDrawerPresented && activeLibrarySection == section {
                isHistoryDrawerPresented = false
            } else {
                activeLibrarySection = section
                isHistoryDrawerPresented = true
            }
        } else {
            isHistoryDrawerPresented.toggle()
        }
    }

    // MARK: - Space Management

    public func selectSpace(_ spaceID: UUID) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        let previousSpaceID = activeSpaceID
        let previousActiveTabID = activeTab?.id
        let now = Date()

        if previousSpaceID != spaceID {
            dismissTransientPopovers()
            clearTabSelection()
        }

        if let previousActiveTabID {
            touchLastAccessed(tabID: previousActiveTabID, at: now)
        }

        if spaces[idx].isArchived {
            spaces[idx].isArchived = false
            spaces[idx].archivedAt = nil
        }
        activeSpaceID = spaceID

        let newActiveTabID = activeTab?.id
        if previousSpaceID != spaceID {
            logBehavior("spaceSwitched", spaceID: spaceID, detail: "from:\(previousSpaceID.uuidString)")
            if let previousActiveTabID, previousActiveTabID != newActiveTabID {
                logBehavior("tabHidden", tabID: previousActiveTabID, spaceID: previousSpaceID)
            }
            if let newActiveTabID, newActiveTabID != previousActiveTabID {
                let tab = tabForLog(newActiveTabID)
                logBehavior("tabShown", tabID: newActiveTabID, spaceID: spaceID, url: tab?.urlString, title: tab?.title)
            }
        }
        if let newActiveTabID {
            stagedAnimationFrozenTabIDs.remove(newActiveTabID)
            touchLastAccessed(tabID: newActiveTabID, at: now)
            managedTabs[newActiveTabID]?.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
            managedTabs[newActiveTabID]?.setMediaPlaybackSuspended(false)
        }

        if previousSpaceID != spaceID {
            if powerSettings.sleepHiddenSpacesOnSwitch {
                sleepTabs(inSpaceID: previousSpaceID, preservingTabID: newActiveTabID)
            } else if let previousActiveTabID, previousActiveTabID != newActiveTabID {
                suspendBackgroundedTab(previousActiveTabID, at: now)
            }
            scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(450))
        }
        scheduleSave()
    }

    public func selectSpaceAtIndex(_ oneBasedIndex: Int) {
        let visible = activeSpaces
        guard oneBasedIndex >= 1, oneBasedIndex <= visible.count else { return }
        selectSpace(visible[oneBasedIndex - 1].id)
    }

    public func selectRelativeSpace(offset: Int) {
        let visible = activeSpaces
        guard visible.count > 1,
              let cur = visible.firstIndex(where: { $0.id == activeSpaceID }) else { return }
        let nextIdx = (cur + offset + visible.count) % visible.count
        selectSpace(visible[nextIdx].id)
    }

    /// Switches to an adjacent Space without wrapping at the ends (used by sidebar two-finger swipe, #89).
    /// Returns true if the active Space actually changed.
    @discardableResult
    public func selectAdjacentSpace(offset: Int) -> Bool {
        let visible = activeSpaces
        guard visible.count > 1,
              let cur = visible.firstIndex(where: { $0.id == activeSpaceID }) else { return false }
        let targetIdx = cur + offset
        guard visible.indices.contains(targetIdx) else { return false }
        selectSpace(visible[targetIdx].id)
        return true
    }

    public func archiveSpace(_ spaceID: UUID) {
        guard activeSpaces.count > 1,
              let idx = spaces.firstIndex(where: { $0.id == spaceID }),
              !spaces[idx].isArchived else {
            showToast("At least one active Space is required")
            return
        }
        if activeSpaceID == spaceID {
            dismissTransientPopovers()
        }
        for tab in spaces[idx].tabs {
            unloadWebView(for: tab.id, reason: "spaceArchived")
        }
        let name = spaces[idx].name
        spaces[idx].isArchived = true
        spaces[idx].archivedAt = Date()
        logBehavior("spaceArchived", spaceID: spaceID, detail: name)

        if activeSpaceID == spaceID {
            if let fallback = activeSpaces.first {
                activeSpaceID = fallback.id
                resumeActiveTabIfNeeded()
            }
        }
        scheduleSave()
        showToast("Archived space \"\(name)\"")
    }

    public func unarchiveSpace(_ spaceID: UUID, activate: Bool = true) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }),
              spaces[idx].isArchived else { return }
        spaces[idx].isArchived = false
        spaces[idx].archivedAt = nil
        logBehavior("spaceRestored", spaceID: spaceID, detail: spaces[idx].name)
        if activate {
            dismissTransientPopovers()
            activeSpaceID = spaceID
            resumeActiveTabIfNeeded()
        }
        scheduleSave()
        showToast("Restored space \"\(spaces[idx].name)\"")
    }

    public func toggleActiveSpacePinnedCollapsed() {
        spaces[activeSpaceIndex].isPinnedSectionCollapsed.toggle()
        scheduleSave()
    }

    public func moveSpace(_ spaceID: UUID, offset: Int) {
        let visibleIDs = activeSpaces.map(\.id)
        guard let pos = visibleIDs.firstIndex(of: spaceID) else { return }
        let targetPos = pos + offset
        guard targetPos >= 0, targetPos < visibleIDs.count else { return }
        let targetID = visibleIDs[targetPos]
        guard let srcIdx = spaces.firstIndex(where: { $0.id == spaceID }),
              let dstIdx = spaces.firstIndex(where: { $0.id == targetID }) else { return }
        spaces.swapAt(srcIdx, dstIdx)
        scheduleSave()
    }

    @discardableResult
    public func createSpace(
        name: String,
        themeColor: SpaceThemeColor = .default,
        primaryColor: RGBAColor? = nil,
        secondaryColor: RGBAColor? = nil,
        isSidebarBlurEnabled: Bool = true,
        sidebarBlurMaterial: SidebarBlurMaterial = .hudWindow,
        sidebarThemeOpacity: Double = 0.60
    ) -> Space {
        dismissTransientPopovers()
        let space = Space(
            name: name.isEmpty ? "Space \(spaces.count + 1)" : name,
            themeColor: themeColor,
            primaryColor: primaryColor,
            secondaryColor: secondaryColor,
            folders: [],
            tabs: [],
            isSidebarBlurEnabled: isSidebarBlurEnabled,
            sidebarBlurMaterial: sidebarBlurMaterial,
            sidebarThemeOpacity: sidebarThemeOpacity
        )
        spaces.append(space)
        activeSpaceID = space.id
        logBehavior("spaceCreated", spaceID: space.id, detail: space.name)
        scheduleSave()
        return space
    }

    public func updateSpace(
        id: UUID,
        name: String,
        themeColor: SpaceThemeColor? = nil,
        primaryColor: RGBAColor? = nil,
        secondaryColor: RGBAColor? = nil,
        isSidebarBlurEnabled: Bool? = nil,
        sidebarBlurMaterial: SidebarBlurMaterial? = nil,
        sidebarThemeOpacity: Double? = nil
    ) {
        guard let idx = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[idx].name = name.isEmpty ? spaces[idx].name : name
        if let themeColor {
            spaces[idx].themeColor = themeColor
            spaces[idx].primaryColor = primaryColor ?? themeColor.darkPrimary
            spaces[idx].secondaryColor = secondaryColor ?? themeColor.darkSecondary
        } else if let primaryColor {
            let migrated = SpaceThemeColor.nearest(from: primaryColor, secondary: secondaryColor ?? primaryColor)
            spaces[idx].themeColor = migrated
            spaces[idx].primaryColor = primaryColor
            spaces[idx].secondaryColor = secondaryColor ?? migrated.darkSecondary
        }
        if let isSidebarBlurEnabled {
            spaces[idx].isSidebarBlurEnabled = isSidebarBlurEnabled
        }
        if let sidebarBlurMaterial {
            spaces[idx].sidebarBlurMaterial = sidebarBlurMaterial
        }
        if let sidebarThemeOpacity {
            spaces[idx].sidebarThemeOpacity = max(0.0, min(1.0, sidebarThemeOpacity))
        }
        scheduleSave()
    }

    public func deleteSpace(_ spaceID: UUID) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        if !spaces[idx].isArchived && activeSpaces.count <= 1 {
            showToast("At least one active Space is required")
            return
        }
        if activeSpaceID == spaceID {
            dismissTransientPopovers()
        }
        for tab in spaces[idx].tabs {
            unloadWebView(for: tab.id, reason: "spaceDeleted")
            clearTabPulseState(for: tab.id)
            tabTranslationStates.removeValue(forKey: tab.id)
            tabDetectedLanguages.removeValue(forKey: tab.id)
        }
        logBehavior("spaceDeleted", spaceID: spaceID, detail: spaces[idx].name)
        spaces.remove(at: idx)
        closedTabStack.removeAll { $0.spaceID == spaceID && !$0.isFavorite }
        if activeSpaceID == spaceID {
            activeSpaceID = activeSpaces.first?.id ?? spaces[0].id
            resumeActiveTabIfNeeded()
        }
        scheduleSave()
    }

    // MARK: - UI Controls

    public func presentCommandBar(mode: CommandBarMode) {
        dismissTransientPopovers()
        commandBarMode = mode
        isCommandBarPresented = true
    }

    public func toggleSidebar() {
        dismissTransientPopovers()
        isSidebarVisible.toggle()
        isSidebarPeekVisible = false
        scheduleSave()
    }

    public func setSidebarWidth(_ width: CGFloat) {
        let clamped = min(380, max(180, width))
        if abs(sidebarWidth - clamped) > 0.1 {
            sidebarWidth = clamped
            scheduleSave()
        }
    }

    public func showToast(
        _ message: String,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        toastMessage = message
        toastActionTitle = actionTitle
        toastActionHandler = action
        toastTask?.cancel()
        let duration: Duration = (actionTitle != nil) ? .milliseconds(4500) : .milliseconds(1800)
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
            self?.toastActionTitle = nil
            self?.toastActionHandler = nil
        }
    }

    public func performToastAction() {
        let handler = toastActionHandler
        toastTask?.cancel()
        toastMessage = nil
        toastActionTitle = nil
        toastActionHandler = nil
        handler?()
    }

    // MARK: - Downloads (#77)

    public var activeDownloadCount: Int {
        downloads.filter { $0.status == .downloading }.count
    }

    public func handleDownloadCreated(_ download: WKDownload, suggestedURL: URL?) {
        _ = downloadManager.attach(download, suggestedURL: suggestedURL)
        logBehavior("downloadStarted", url: suggestedURL?.absoluteString)
        showToast("ダウンロードを開始しました", actionTitle: "一覧を表示") { [weak self] in
            self?.openDownloadsLibrary()
        }
    }

    public func openDownloadsLibrary() {
        dismissTransientPopovers()
        activeLibrarySection = .downloads
        isHistoryDrawerPresented = true
    }

    public func cancelDownload(id: UUID) {
        downloadManager.cancelDownload(id: id)
    }

    public func retryDownload(id: UUID) {
        let webView = loadedActiveManagedTab?.webView ?? managedTabs.values.first?.webView
        downloadManager.retryDownload(id: id, using: webView)
    }

    public func revealDownloadInFinder(id: UUID) {
        downloadManager.revealInFinder(id: id)
    }

    public func openDownload(id: UUID) {
        downloadManager.openDownloadedFile(id: id)
    }

    public func removeDownload(id: UUID) {
        downloadManager.removeItem(id: id)
    }

    public func clearCompletedDownloads() {
        downloadManager.clearFinishedItems()
    }

    // MARK: - App Update Check (GitHub Releases, #86)

    public func checkForUpdates(userInitiated: Bool = true) {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        Task { @MainActor [weak self] in
            let result = await UpdateCheckService.checkForUpdates()
            guard let self else { return }
            self.isCheckingForUpdates = false
            self.updateCheckResult = result
            switch result {
            case .updateAvailable(let release):
                self.showToast(
                    "Arch v\(release.version) が利用可能です",
                    actionTitle: "リリースを開く"
                ) { [weak self] in
                    self?.openTab(url: release.htmlURL, activate: true)
                }
            case .upToDate(let current):
                if userInitiated {
                    self.showToast("Arch v\(current) は最新バージョンです")
                }
            case .failed(let reason):
                if userInitiated {
                    self.showToast("更新の確認に失敗しました: \(reason)")
                }
            }
        }
    }
}
