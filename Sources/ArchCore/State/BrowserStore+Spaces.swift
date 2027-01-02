import Foundation
@preconcurrency import WebKit

extension BrowserStore {
    // MARK: - ライブラリの表示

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
        let visible = visibleTabIDs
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
            tabActivity[newActiveTabID].isAnimationFrozen = false
            touchLastAccessed(tabID: newActiveTabID, at: now)
            managedTabs[newActiveTabID]?.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
            managedTabs[newActiveTabID]?.setMediaPlaybackSuspended(false)
        }

        if previousSpaceID != spaceID {
            if powerSettings.sleepHiddenSpacesOnSwitch {
                sleepTabs(inSpaceID: previousSpaceID, preservingTabID: newActiveTabID)
            }
            settleVisibleTabs(since: visible)
            warmup.scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(450))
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
            showToast(L10n.tr("スペースは 1 つ以上必要です"))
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
        history.schedulePrewarm()
        showToast(L10n.tr("スペース「\(name)」をアーカイブしました"))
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
        history.schedulePrewarm()
        showToast(L10n.tr("スペース「\(spaces[idx].name)」を復元しました"))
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
        history.schedulePrewarm()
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
            history.schedulePrewarm()
        }
        scheduleSave()
    }

    public func deleteSpace(_ spaceID: UUID) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        if !spaces[idx].isArchived && activeSpaces.count <= 1 {
            showToast(L10n.tr("スペースは 1 つ以上必要です"))
            return
        }
        if activeSpaceID == spaceID {
            dismissTransientPopovers()
        }
        let deleted = spaces[idx]
        let wasActive = activeSpaceID == spaceID
        for tab in spaces[idx].tabs {
            unloadWebView(for: tab.id, reason: "spaceDeleted")
            pulses.clear(tab.id)
            translator.statuses.removeValue(forKey: tab.id)
            translator.detectedLanguages.removeValue(forKey: tab.id)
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
        history.schedulePrewarm()
        showToast(L10n.tr("スペース「\(deleted.name)」を削除しました"), actionTitle: L10n.tr("元に戻す")) { [weak self] in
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
        let change = {
            self.isSidebarVisible.toggle()
            self.isSidebarPeekVisible = false
        }
        if let sidebarToggleMotion { sidebarToggleMotion(change) } else { change() }
        scheduleSave()
    }

    internal func showSidebarPeek(_ isVisible: Bool) {
        let change = { [weak self] in
            guard let self else { return }
            self.isSidebarPeekVisible = isVisible && self.isCompactSidebarMode
        }
        if let sidebarPeekMotion { sidebarPeekMotion(isVisible, change) } else { change() }
    }

    internal func rearrangeSidebar(_ change: () -> Void) {
        if let sidebarMotion { sidebarMotion(change) } else { change() }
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
        chrome.activeDownloadCount
    }

    public func handleDownloadCreated(_ download: WKDownload, suggestedURL: URL?) {
        _ = downloadManager.attach(download, suggestedURL: suggestedURL)
        logBehavior("downloadStarted", url: suggestedURL?.absoluteString)
        showToast(L10n.tr("ダウンロードを開始しました"), actionTitle: L10n.tr("一覧を表示")) { [weak self] in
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
                    L10n.tr("Arch v\(release.version) が利用可能です"),
                    actionTitle: L10n.tr("リリースを開く")
                ) { [weak self] in
                    self?.openTab(url: release.htmlURL, activate: true)
                }
            case .upToDate(let current):
                if userInitiated {
                    self.showToast(L10n.tr("Arch v\(current) は最新バージョンです"))
                }
            case .failed(let reason):
                if userInitiated {
                    self.showToast(L10n.tr("更新の確認に失敗しました: \(reason)"))
                }
            }
        }
    }
}
