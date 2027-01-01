import AppKit
import Foundation
import SwiftUI
import WebKit

@MainActor
extension BrowserStore {
    // MARK: - WebView Lifecycle

    internal func makeTabEngineConfiguration() -> TabEngineConfiguration {
        TabEngineConfiguration(
            contentRuleLists: compiledContentRuleLists,
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlockRules,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: appearanceSettings.useOverlayScrollbars,
            webFontConfig: appearanceSettings.webFontConfig,
            experimentalSettings: effectiveExperimentalSettings,
            bitwardenSettings: bitwardenSettings
        )
    }

    internal func refreshUserScriptsInAllTabs() {
        let config = makeTabEngineConfiguration()
        for managed in managedTabs.values {
            managed.updateUserScripts(configuration: config, scriptTemplates: tabScriptTemplates)
        }
    }

    /// Resolves the `WKWebsiteDataStore(forIdentifier:)` UUID for `tab`:
    /// per-tab `sessionProfileID` takes precedence over Grid/Space defaults (#92).
    public func resolvedWebsiteDataStoreID(for tab: BrowserTab, in space: Space) -> UUID {
        if let customProfileID = tab.sessionProfileID {
            return customProfileID
        }
        return tab.isFavorite ? favoritesProfileID : space.profileID
    }

    @discardableResult
    public func ensureManagedTab(for tab: BrowserTab, in space: Space) -> ManagedWebTab {
        if let existing = managedTabs[tab.id] {
            return existing
        }

        let resolvedProfileID = resolvedWebsiteDataStoreID(for: tab, in: space)
        let inheritedSessionID = tab.sessionProfileID
        let managed = ManagedWebTab(
            tab: tab,
            space: space,
            profileID: resolvedProfileID,
            configuration: makeTabEngineConfiguration(),
            scriptTemplates: tabScriptTemplates,
            autoStartLoad: false
        )
        managed.hydrationGraceDelay = deepSuspendGraceDelay

        managed.onMetadataChanged = { [weak self] tabID, title, urlString in
            self?.updateTabMetadata(tabID: tabID, title: title, urlString: urlString)
        }
        // タイルは全スペース共通で、タブも移動できる。作成時のスペースではなく、いまの所属先で開く。
        managed.onOpenNewTab = { [weak self, id = managed.tabID] url, _ in
            guard let self else { return }
            let spaceID = self.spaceID(ofTab: id) ?? self.activeSpaceID
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                _ = self.openTab(url: url, inSpaceID: spaceID, activate: true, sessionProfileID: inheritedSessionID)
            }
        }
        managed.onOpenBackgroundTab = { [weak self, id = managed.tabID] url, _ in
            guard let self else { return }
            let spaceID = self.spaceID(ofTab: id) ?? self.activeSpaceID
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                _ = self.openTab(url: url, inSpaceID: spaceID, activate: false, sessionProfileID: inheritedSessionID)
            }
        }
        // 非同期の完了通知でも実際に操作したタブに帰属させる。
        (managed.webView as? ArchWebView)?.onPowerTransition = { [weak self, id = managed.tabID] kind, detail in
            self?.logDiagnostic(kind, tabID: id, detail: detail)
        }
        managed.onDidCommitNavigation = { [weak self] tabID, url in
            if self?.responseTimingID == tabID {
                self?.continueResponseTiming(on: tabID, url: url)
            }
            if self?.backgroundVideoID == tabID { self?.endBackgroundVideo() }
            self?.handleTabDidCommitNavigation(tabID: tabID)
        }
        managed.onDidFinishLoad = { [weak self] tabID, url in
            self?.handleTabDidFinishLoad(tabID: tabID, url: url)
        }
        managed.onDidFailLoad = { [weak self] tabID in
            if self?.managedTabs[tabID]?.webView.isLoading != true {
                self?.pendingNavigationKindByTabID.removeValue(forKey: tabID)
            }
            self?.handleTabDidFailLoad(tabID: tabID)
        }
        managed.onDidFailLoadWithError = { [weak self] tabID, url, detail in
            guard let self else { return }
            self.logBehavior("tabLoadFailed", tabID: tabID, spaceID: self.spaceID(ofTab: tabID), url: url?.absoluteString, detail: detail)
        }
        managed.onInitialLoadMilestone = { [weak self] tabID, milestone, elapsedMs, url, detail in
            guard let self else { return }
            if milestone == "didFinish" {
                self.measureTileContentReady(tabID: tabID)
            }
            self.logBehavior(
                "tabLoadTiming",
                tabID: tabID,
                spaceID: self.spaceID(ofTab: tabID),
                url: url?.absoluteString,
                detail: "\(milestone) +\(elapsedMs)ms \(detail)"
            )
        }
        managed.onTransportEvent = { [weak self, id = managed.tabID] kind, detail in
            guard let self else { return }
            if kind == "responseTiming", self.responseTimingID != id { return }
            self.logBehavior(kind, tabID: id, spaceID: self.spaceID(ofTab: id), detail: detail)
        }
        managed.onClientError = { [weak self] tabID, url, detail in
            guard let self else { return }
            let enabled = url?.host.map { self.adBlockSettings.isActive(forHost: $0) } ?? false
            self.logBehavior("pageClientError", tabID: tabID, spaceID: self.spaceID(ofTab: tabID),
                             url: url?.host, detail: "\(detail) filterSetting=\(enabled)")
        }
        managed.onWebProcessTerminated = { [weak self] tabID, url in
            guard let self else { return }
            self.logBehavior("webProcessTerminated", tabID: tabID, spaceID: self.spaceID(ofTab: tabID), url: url?.absoluteString)
        }
        managed.onDownloadCreated = { [weak self] download, url in
            self?.handleDownloadCreated(download, suggestedURL: url)
        }
        managed.onFaviconChanged = { [weak self] tabID, iconURLString in
            self?.updateTabFavicon(tabID: tabID, iconURLString: iconURLString)
        }
        managed.onAudioPlaybackStateChanged = { [weak self] tabID, isPlaying in
            self?.handleTabAudioStateChanged(tabID: tabID, isPlaying: isPlaying)
        }
        managed.onVideoMeasurement = { [weak self, weak managed] in
            guard let self, let managed, self.backgroundVideoID == managed.tabID,
                  self.managedTabs[managed.tabID] === managed else { return }
            self.refreshVideoPanel()
        }
        managed.onBackgroundVideoRemoved = { [weak self, weak managed] in
            guard let self, let managed, self.backgroundVideoID == managed.tabID,
                  self.managedTabs[managed.tabID] === managed else { return }
            self.endBackgroundVideo()
        }
        managed.onWebAuthnCreate = { [weak self] req in
            self?.handleWebAuthnCreate(req)
        }
        managed.onWebAuthnGet = { [weak self] req in
            self?.handleWebAuthnGet(req)
        }
        managed.onCredentialsSubmitted = { [weak self] url, host, title, username, password in
            self?.handleCredentialsSubmitted(url: url, host: host, title: title, username: username, password: password)
        }

        if tab.id == activeTab?.id { managed.markActivatedByUser() }
        // 読み込みの最初から通信を数えるため、開始前に監視を付ける。
        if powerSettings.freezePrewarmedFavorites, sharedFavorites.contains(where: { $0.id == tab.id }) {
            managed.startNetworkActivityTracking()
        }
        managedTabs[tab.id] = managed
        loadedTabIDs.insert(tab.id)
        syncIdleSleepMonitorState()
        if tab.id == activeTab?.id && !contentReadyTabIDs.contains(tab.id) {
            scheduleDisplayHoldFallbackIfNeeded(for: tab.id)
        }
        logBehavior("tabWebViewAttached", tabID: tab.id, spaceID: space.id, url: tab.urlString, title: tab.title)
        managed.setPageZoom(effectivePageZoom(forHost: URLResolver.host(for: tab.url)))
        if mutedTabIDs.contains(tab.id) {
            managed.setAudioMuted(true)
        }
        if openMainWindowCount > 0 {
            // Defer initial load until OpaqueWebHostNSView attaches this WebView to the live
            // NSWindow (~1 frame, with an 80ms fallback) so WebKit never cold-starts the page
            // off-window at 0×0 bounds with background priority (#99).
            managed.scheduleInitialLoadOnWindowAttach()
        } else {
            managed.startInitialLoadIfNeeded()
        }
        return managed
    }

    /// Detaches a tab's WebView. `reason` names the path that decided the unload
    /// ("idleSleep", "manualSleepAll", "spaceSwitchSleep", "tabDeleted", …) and is
    /// recorded in the behavior log, so power decisions can be audited afterwards.
    internal func unloadWebView(for tabID: UUID, reason: String = "other") {
        deferredDrawerTitles.removeValue(forKey: tabID)
        dismissWebAuthnPrompt(forTab: tabID)
        stopResponseTiming(for: tabID)
        pendingNavigationKindByTabID.removeValue(forKey: tabID)
        if loadedTabIDs.contains(tabID) {
            let tab = tabForLog(tabID)
            logBehavior("tabWebViewDetached", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title, detail: reason)
        }
        if backgroundVideoID == tabID { endBackgroundVideo() }
        if let managed = managedTabs.removeValue(forKey: tabID) {
            managed.teardown()
        }
        displayHoldReleaseTasks.removeValue(forKey: tabID)?.cancel()
        if heldDisplayTabID == tabID {
            heldDisplayTabID = nil
        }
        prewarmingFavoriteTabIDs.remove(tabID)
        warmFrozenTabIDs.remove(tabID)
        favoriteSettleTasks.removeValue(forKey: tabID)?.cancel()
        favoriteSettleFailedAt.removeValue(forKey: tabID)
        tileLoadMeasureTasks.removeValue(forKey: tabID)?.cancel()
        if hoveredFavoriteTabID == tabID {
            hoverPrewarmTask?.cancel()
            hoverPrewarmTask = nil
            hoveredFavoriteTabID = nil
        }
        loadedTabIDs.remove(tabID)
        mutedTabIDs.remove(tabID)
        contentReadyTabIDs.remove(tabID)
        lastAudibleAtByTabID.removeValue(forKey: tabID)
        silentBackgroundedTabIDs.remove(tabID)
        audibleSnapshotTabIDs.remove(tabID)
        sleepDisablerSnapshotTabIDs.remove(tabID)
        powerKeptLoggedTabIDs.remove(tabID)
        stagedAnimationFrozenTabIDs.remove(tabID)
        syncIdleSleepMonitorState()
    }

    internal func resumeActiveTabIfNeeded() {
        guard let id = activeTab?.id else { return }
        silentBackgroundedTabIDs.remove(id)
        stagedAnimationFrozenTabIDs.remove(id)
        warmFrozenTabIDs.remove(id)
        managedTabs[id]?.markActivatedByUser()
        touchLastAccessed(tabID: id, at: Date())
        recordDiagnosticBreadcrumb("resumeTab.powerState")
        managedTabs[id]?.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
        // 長時間休止・スリープ復帰直後の AppKit アクティブ化トランザクション内で
        // WebKit 同期 IPC（media 再開・firstResponder・JS 評価）を一斉投入しないよう次ターンへ分散する (#122)。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeTab?.id == id, self.isBrowserForegroundVisible else { return }
            self.recordDiagnosticBreadcrumb("resumeTab.mediaAndCaret")
            self.managedTabs[id]?.setMediaPlaybackSuspended(false)
            let hasActiveChromeTextInput = self.isCommandBarPresented
                || self.isFindBarPresented
                || self.inlineRenamingTabID != nil
                || self.inlineRenamingFolderID != nil
            self.managedTabs[id]?.restoreCaretAndInputReadinessIfNeeded(allowFirstResponderRestore: !hasActiveChromeTextInput)
            self.recordDiagnosticBreadcrumb("resumeTab.completed")
        }
    }

    // 指追従中は期限だけを延長し、イベントごとのタスク生成を避ける。
    internal func deferHistoryDrawerTitles() {
        drawerTitleDeadline = .now + .seconds(LibraryDrawerAnimation.historyDuration) + .milliseconds(60)
        guard drawerTitleTask == nil else { return }
        drawerTitleTask = Task { @MainActor [weak self] in
            while let deadline = self?.drawerTitleDeadline, deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
            guard let self else { return }
            drawerTitleTask = nil
            let titles = deferredDrawerTitles
            deferredDrawerTitles.removeAll()
            for (id, title) in titles {
                updateTabMetadata(tabID: id, title: title, urlString: nil)
            }
        }
    }

    internal func updateTabMetadata(tabID: UUID, title: String?, urlString: String?) {
        // URL変更は即時に処理し、前のページのタイトルが遅れて反映されるのを防ぐ。
        if let urlString, !urlString.isEmpty {
            if title != nil || tab(withID: tabID)?.urlString != urlString {
                deferredDrawerTitles.removeValue(forKey: tabID)
            }
        } else if drawerTitleTask != nil, let title, !title.isEmpty {
            deferredDrawerTitles[tabID] = title
            return
        }
        var didChange = false
        var didChangeHost = false
        var didChangeURL = false
        var updatedTitle: String?
        var updatedURL: String?
        var tabSpaceID: UUID?

        mutateTab(tabID) { tab, spaceID in
            tabSpaceID = spaceID
            let previousHost = URLResolver.host(for: tab.url)
            if let title, !title.isEmpty, tab.title != title {
                tab.title = title
                if (tab.isPinned || tab.isFavorite) && !tab.canResetToPinnedURL {
                    tab.pinnedTitle = title
                }
                didChange = true
            }
            if let urlString, !urlString.isEmpty, tab.urlString != urlString {
                tab.urlString = urlString
                didChange = true
                didChangeURL = true
                let nextHost = URLResolver.host(for: URL(string: urlString))
                didChangeHost = (previousHost != nextHost)
                if didChangeHost {
                    tabsAwaitingFaviconAfterHostChange.insert(tabID)
                }
            }
            updatedTitle = tab.title
            updatedURL = tab.urlString
        }
        if didChange {
            scheduleSave()
        }
        if let urlString, !urlString.isEmpty {
            // Clear stale translation state when tab navigates to another URL
            if case .translated = tabTranslationStates[tabID] {
                tabTranslationStates[tabID] = .idle
            } else if didChangeURL {
                cancelTranslation(forTab: tabID)
            }
            tabDetectedLanguages.removeValue(forKey: tabID)
            if didChangeHost && activeTab?.id == tabID {
                dismissTransientPopovers()
            }
        }

        if let finalURL = updatedURL, !finalURL.isEmpty {
            if let managed = managedTabs[tabID] {
                let targetZoom = effectivePageZoom(forHost: URLResolver.host(for: URL(string: finalURL)))
                managed.setPageZoom(targetZoom)
            }
            if urlString?.isEmpty == false {
                // 別サイトへ移った直後の題名は前のページのもの。新しい題名が届くまで URL を仮の題名にする。
                recordHistory(
                    title: didChangeHost ? (title ?? finalURL) : (updatedTitle ?? finalURL),
                    urlString: finalURL,
                    spaceID: tabSpaceID
                )
            } else if let title, !title.isEmpty {
                updateHistoryTitle(title, urlString: finalURL)
            }
        }

        if didChangeURL, let finalURL = updatedURL, !finalURL.isEmpty {
            triggerTabPulse(tabID, coalesceInterval: .milliseconds(300))
            if tabID == activeTab?.id && isFindBarPresented {
                resetFindMatchCountsForContextChange()
            }
            // Label the transition with a store-initiated kind when one is pending
            // (back / forward / reload / typed); anything else arrived through the
            // page itself (link click, script, redirect chain).
            var transitionKind = "linkOrScript"
            if let pending = pendingNavigationKindByTabID.removeValue(forKey: tabID),
               Date().timeIntervalSince(pending.at) < 10 {
                transitionKind = pending.kind
            }
            logBehavior("navigation", tabID: tabID, spaceID: tabSpaceID, url: finalURL, title: updatedTitle, detail: transitionKind)
        }
    }

    internal func updateTabFavicon(tabID: UUID, iconURLString: String) {
        tabsAwaitingFaviconAfterHostChange.remove(tabID)
        guard !iconURLString.isEmpty else { return }
        let didChange = mutateTab(tabID) { tab, _ -> Bool in
            var changed = false
            if tab.faviconURLString != iconURLString {
                tab.faviconURLString = iconURLString
                changed = true
            }
            if tab.isPinned || tab.isFavorite {
                let currentHost = URLResolver.host(for: tab.url)
                let homeHost = URLResolver.host(for: tab.homeURL)
                if tab.pinnedFaviconURLString == nil || (currentHost != nil && currentHost == homeHost) {
                    if tab.pinnedFaviconURLString != iconURLString {
                        tab.pinnedFaviconURLString = iconURLString
                        changed = true
                    }
                }
            }
            return changed
        } ?? false
        if didChange {
            scheduleSave()
        }
    }

    internal func clearTabFaviconIfUnreported(tabID: UUID) {
        guard tabsAwaitingFaviconAfterHostChange.remove(tabID) != nil else { return }
        let didChange = mutateTab(tabID) { tab, _ -> Bool in
            guard tab.faviconURLString != nil else { return false }
            tab.faviconURLString = nil
            return true
        } ?? false
        if didChange {
            scheduleSave()
        }
    }

}
