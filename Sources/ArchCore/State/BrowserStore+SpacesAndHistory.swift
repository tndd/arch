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

    /// 履歴ドロワーの初回・再展開を 0ms にするためのタブ別軽量データキャッシュ (#157)。
    internal func cachedHistoryTimeline(for tab: HistoryPanelSubTab) -> CachedHistoryTimeline {
        let key = HistorySourceKey(revision: historyRevision, tab: tab, spacesRevision: spacesThemeRevision)
        if let cached = historyTimelineCaches[tab], cached.key == key {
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
        historyTimelineCaches[tab] = built
        return built
    }

    /// 履歴・スペース更新後にデバウンス付きでバックグラウンド先読みを再実行し、
    /// 閲覧直後の Cmd+Y でもメインスレッド同期パースに落ちないようにする (#157)。
    internal func scheduleHistoryPrewarm(delay: Duration = .milliseconds(250)) {
        cancelHistoryPreparation()
        historyPrewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.prepareHistoryTimelineIfNeeded()
        }
    }

    /// 起動後アイドル時や履歴更新後に、タイムラインキャッシュと直近 Favicon のディスク先読みをバックグラウンド実行する。
    internal func prewarmHistoryTimelineCache() {
        _ = historyPreparationTask()
    }

    internal func prepareHistoryTimelineIfNeeded() async {
        await historyPreparationTask()?.value
    }

    private var historyPreparationKey: HistorySourceKey {
        HistorySourceKey(revision: historyRevision, tab: .history, spacesRevision: spacesThemeRevision)
    }

    // データ先読みと非表示パネルの準備可否は同じ条件で決める。
    internal var historyPreparationSource: HistorySourceKey? {
        guard !history.isEmpty, !systemPowerProfile.isConstrainedPower,
              suppressedHistoryPreparationRevision != historyRevision else { return nil }
        return historyPreparationKey
    }

    internal func cancelHistoryPreparation() {
        historyPrewarmTask?.cancel()
        historyPreparation?.task.cancel()
        historyPreparation = nil
    }

    // アイドル時の先読みとパネル準備で同じ解析処理を共有する。
    internal func historyPreparationTask() -> Task<Void, Never>? {
        guard let key = historyPreparationSource,
              historyTimelineCaches[.history]?.key != key else { return nil }
        if let existing = historyPreparation, existing.key == key { return existing.task }
        historyPreparation?.task.cancel()
        let entriesSnapshot = history
        let spacesSnapshot = spaces
        let task = Task(priority: .utility) { [weak self] in
            defer {
                if !Task.isCancelled { self?.historyPreparation = nil }
            }
            guard !Task.isCancelled else { return }
            guard let built = await Self.buildHistoryCache(entries: entriesSnapshot, spaces: spacesSnapshot, key: key) else { return }

            guard let self, !Task.isCancelled, self.historyPreparationSource == key else { return }
            self.historyTimelineCaches[.history] = built.0
            if !built.1.isEmpty {
                await FaviconCache.shared.warmMemoryCacheFromDisk(forHosts: built.1, isDarkBackground: false)
            }
        }
        historyPreparation = (key, task)
        return task
    }

    // 同じタスクのままメインアクターを離れ、更新やメモリ圧迫によるキャンセルを解析中にも反映する。
    nonisolated private static func buildHistoryCache(
        entries: [HistoryEntry], spaces: [Space], key: HistorySourceKey
    ) async -> (CachedHistoryTimeline, [String])? {
        guard let index = try? HistoryTimelineBuilder.prepare(
            entries: entries, spaces: spaces, checkCancellation: Task.checkCancellation
        ), !Task.isCancelled else { return nil }
        let cached = CachedHistoryTimeline(
            key: key, index: index,
            defaultResult: index.result(query: "", filter: .all, bundle: true, expanded: []),
            archivedCount: entries.reduce(into: 0) { if $1.isArchived { $0 += 1 } }
        )
        var hosts: [String] = []
        var seen = Set<String>()
        for item in index.items {
            guard !Task.isCancelled else { return nil }
            if let host = item.host, !host.isEmpty, seen.insert(host).inserted {
                hosts.append(host)
                if hosts.count == 60 { break }
            }
        }
        return (cached, hosts)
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
                let entry = history[firstIdx]
                updateRecordedHistory { cached in
                    guard let index = cached.index.replacingTitle(at: firstIdx, entry: entry, spaces: spaces),
                          let result = cached.defaultResult.replacingTitle(with: index.items[firstIdx]) else { return nil }
                    return (index, result)
                }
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
        updateRecordedHistory(newHost: URLResolver.host(for: entry.url)) {
            let index = $0.index.prepending(entry: entry, spaces: spaces)
            return (index, index.result(query: "", filter: .all, bundle: true, expanded: []))
        }
    }

    /// 読み込み中に届いた題名を、直近の訪問へ反映する。題名の変化は新しい訪問ではない。
    /// 未読数などで変わり続ける題名を追わないよう、仮の題名か訪問直後の記録だけを直す。
    internal func updateHistoryTitle(_ title: String, urlString: String, now: Date = Date()) {
        guard let index = history.prefix(50).firstIndex(where: { !$0.isArchived && $0.urlString == urlString }),
              history[index].title != title,
              history[index].title == urlString || now.timeIntervalSince(history[index].visitedAt) < 30 else { return }
        history[index].title = title
        let entry = history[index]
        updateRecordedHistory { cached in
            guard let updated = cached.index.replacingTitle(at: index, entry: entry, spaces: spaces),
                  let result = cached.defaultResult.replacingTitle(with: updated.items[index]) else { return nil }
            return (updated, result)
        }
    }

    private func updateRecordedHistory(
        newHost: String? = nil,
        update: (CachedHistoryTimeline) -> (HistoryTimelineBuilder.Index, HistoryTimelineBuilder.Result)?
    ) {
        let previousKey = historyPreparationKey
        historyRevision += 1
        scheduleHistorySave()
        guard let cached = historyTimelineCaches[.history], cached.key == previousKey,
              let (index, result) = update(cached) else {
            scheduleHistoryPrewarm()
            return
        }
        let key = historyPreparationKey
        historyTimelineCaches[.history] = CachedHistoryTimeline(
            key: key, index: index, defaultResult: result, archivedCount: cached.archivedCount
        )
        guard let host = newHost, !host.isEmpty else { return }
        cancelHistoryPreparation()
        guard historyPreparationSource != nil else { return }
        historyPrewarmTask = Task {
            guard !Task.isCancelled else { return }
            await FaviconCache.shared.warmMemoryCacheFromDisk(forHosts: [host], isDarkBackground: false)
        }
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
        scheduleHistoryPrewarm()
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
        scheduleHistoryPrewarm()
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
        scheduleHistoryPrewarm()
    }

    public func deleteHistoryEntry(_ id: UUID) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        redactBehaviorLog(urls: [history.remove(at: index).urlString])
        historyRevision += 1
        scheduleHistorySave()
        scheduleHistoryPrewarm()
    }

    public func deleteHistoryEntries(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let before = history.count
        let removedURLs = Set(history.lazy.filter { ids.contains($0.id) }.map(\.urlString))
        history.removeAll { ids.contains($0.id) }
        let removed = before - history.count
        guard removed > 0 else { return }
        historyRevision += 1
        scheduleHistorySave()
        scheduleHistoryPrewarm()
        redactBehaviorLog(urls: removedURLs)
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
        scheduleHistoryPrewarm()
        redactBehaviorLog(urls: nil)
        showToast("履歴を消去しました")
    }

    public func clearArchivedHistory() {
        let before = history.count
        history.removeAll { $0.isArchived }
        guard history.count != before else { return }
        historyRevision += 1
        scheduleHistorySave()
        scheduleHistoryPrewarm()
        showToast("アーカイブを消去しました")
    }

    public func openHistoryDrawer(initialQuery: String) {
        dismissTransientPopovers()
        pendingHistorySearchQuery = initialQuery
        activeLibrarySection = .history
        isHistoryDrawerPresented = true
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
            spacesThemeRevision += 1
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
        spacesThemeRevision += 1
        logBehavior("spaceArchived", spaceID: spaceID, detail: name)

        if activeSpaceID == spaceID {
            if let fallback = activeSpaces.first {
                activeSpaceID = fallback.id
                resumeActiveTabIfNeeded()
            }
        }
        scheduleSave()
        scheduleHistoryPrewarm()
        showToast("Archived space \"\(name)\"")
    }

    public func unarchiveSpace(_ spaceID: UUID, activate: Bool = true) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }),
              spaces[idx].isArchived else { return }
        spaces[idx].isArchived = false
        spaces[idx].archivedAt = nil
        spacesThemeRevision += 1
        logBehavior("spaceRestored", spaceID: spaceID, detail: spaces[idx].name)
        if activate {
            dismissTransientPopovers()
            changeActiveTab { activeSpaceID = spaceID }
        }
        scheduleSave()
        scheduleHistoryPrewarm()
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
        spacesThemeRevision += 1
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
        spacesThemeRevision += 1
        changeActiveTab { activeSpaceID = space.id }
        logBehavior("spaceCreated", spaceID: space.id, detail: space.name)
        scheduleSave()
        scheduleHistoryPrewarm()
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
        let oldName = spaces[idx].name
        let oldColor = spaces[idx].themeColor
        spaces[idx].name = name.isEmpty ? spaces[idx].name : name
        if let themeColor {
            spaces[idx].themeColor = themeColor
        } else if let primaryColor {
            spaces[idx].themeColor = SpaceThemeColor.nearest(from: primaryColor, secondary: secondaryColor ?? primaryColor)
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
        if spaces[idx].name != oldName || spaces[idx].themeColor != oldColor {
            spacesThemeRevision += 1
            scheduleHistoryPrewarm()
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
        let deleted = spaces[idx]
        let wasActive = activeSpaceID == spaceID
        for tab in spaces[idx].tabs {
            unloadWebView(for: tab.id, reason: "spaceDeleted")
            clearTabPulseState(for: tab.id)
            tabTranslationStates.removeValue(forKey: tab.id)
            tabDetectedLanguages.removeValue(forKey: tab.id)
        }
        logBehavior("spaceDeleted", spaceID: spaceID, detail: spaces[idx].name)
        spaces.remove(at: idx)
        spacesThemeRevision += 1
        closedTabStack.removeAll { $0.spaceID == spaceID && !$0.isFavorite }
        if activeSpaceID == spaceID {
            activeSpaceID = activeSpaces.first?.id ?? spaces[0].id
            presentActiveTab()
        }
        scheduleWebsiteDataRemoval(deleted.profileID)
        scheduleHistoryPrewarm()
        showToast("スペース「\(deleted.name)」を削除しました", actionTitle: "元に戻す") { [weak self] in
            self?.restoreDeletedSpace(deleted, at: idx, wasActive: wasActive)
        }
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
