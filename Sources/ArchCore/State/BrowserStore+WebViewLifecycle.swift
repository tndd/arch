import AppKit
import Foundation
import WebKit

@MainActor
extension BrowserStore {
    // MARK: - WebView Lifecycle

    @discardableResult
    public func ensureManagedTab(for tab: BrowserTab, in space: Space) -> ManagedWebTab {
        if let existing = managedTabs[tab.id] {
            return existing
        }

        let resolvedProfileID = tab.isFavorite ? favoritesProfileID : space.profileID
        let managed = ManagedWebTab(
            tab: tab,
            space: space,
            profileID: resolvedProfileID,
            contentRuleLists: compiledContentRuleLists,
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlockRules,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: appearanceSettings.useOverlayScrollbars,
            webFontConfig: appearanceSettings.webFontConfig,
            experimentalSettings: experimentalSettings,
            bitwardenSettings: bitwardenSettings
        )

        managed.onMetadataChanged = { [weak self] tabID, title, urlString in
            self?.updateTabMetadata(tabID: tabID, title: title, urlString: urlString)
        }
        managed.onOpenNewTab = { [weak self] url, spaceID in
            self?.openTab(url: url, inSpaceID: spaceID, activate: true)
        }
        managed.onDidCommitNavigation = { [weak self] tabID, _ in
            self?.handleTabDidCommitNavigation(tabID: tabID)
        }
        managed.onDidFinishLoad = { [weak self] tabID, url in
            self?.handleTabDidFinishLoad(tabID: tabID, url: url)
        }
        managed.onDidFailLoad = { [weak self] tabID in
            self?.handleTabDidFailLoad(tabID: tabID)
        }
        managed.onFaviconChanged = { [weak self] tabID, iconURLString in
            self?.updateTabFavicon(tabID: tabID, iconURLString: iconURLString)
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

        managedTabs[tab.id] = managed
        loadedTabIDs.insert(tab.id)
        if tab.id == activeTab?.id && !contentReadyTabIDs.contains(tab.id) {
            scheduleDisplayHoldFallbackIfNeeded(for: tab.id)
        }
        logBehavior("tabWebViewAttached", tabID: tab.id, spaceID: space.id, url: tab.urlString, title: tab.title)
        managed.setPageZoom(effectivePageZoom(forHost: URLResolver.host(for: tab.url)))
        return managed
    }

    /// Detaches a tab's WebView. `reason` names the path that decided the unload
    /// ("idleSleep", "manualSleepAll", "spaceSwitchSleep", "tabDeleted", …) and is
    /// recorded in the behavior log, so power decisions can be audited afterwards.
    internal func unloadWebView(for tabID: UUID, reason: String = "other") {
        if loadedTabIDs.contains(tabID) {
            let tab = tabForLog(tabID)
            logBehavior("tabWebViewDetached", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title, detail: reason)
        }
        if let managed = managedTabs.removeValue(forKey: tabID) {
            managed.teardown()
        }
        displayHoldReleaseTasks.removeValue(forKey: tabID)?.cancel()
        prewarmingFavoriteTabIDs.remove(tabID)
        loadedTabIDs.remove(tabID)
        contentReadyTabIDs.remove(tabID)
        lastAudibleAtByTabID.removeValue(forKey: tabID)
        silentBackgroundedTabIDs.remove(tabID)
        audibleSnapshotTabIDs.remove(tabID)
        sleepDisablerSnapshotTabIDs.remove(tabID)
        powerKeptLoggedTabIDs.remove(tabID)
    }

    internal func resumeActiveTabIfNeeded() {
        guard let id = activeTab?.id else { return }
        silentBackgroundedTabIDs.remove(id)
        touchLastAccessed(tabID: id, at: Date())
        managedTabs[id]?.setBackgroundPowerState(false, settings: experimentalSettings)
        managedTabs[id]?.setMediaPlaybackSuspended(false)
    }

    internal func updateTabMetadata(tabID: UUID, title: String?, urlString: String?) {
        var didChange = false
        var didChangeHost = false
        var didChangeURL = false
        var updatedTitle: String?
        var updatedURL: String?
        var tabSpaceID: UUID?

        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            tabSpaceID = activeSpaceID
            let previousHost = URLResolver.host(for: sharedFavorites[fIdx].url)
            if let title, !title.isEmpty, sharedFavorites[fIdx].title != title {
                sharedFavorites[fIdx].title = title
                if !sharedFavorites[fIdx].canResetToPinnedURL {
                    sharedFavorites[fIdx].pinnedTitle = title
                }
                didChange = true
            }
            if let urlString, !urlString.isEmpty, sharedFavorites[fIdx].urlString != urlString {
                sharedFavorites[fIdx].urlString = urlString
                didChange = true
                didChangeURL = true
                let nextHost = URLResolver.host(for: URL(string: urlString))
                didChangeHost = (previousHost != nextHost)
                if didChangeHost {
                    tabsAwaitingFaviconAfterHostChange.insert(tabID)
                }
            }
            updatedTitle = sharedFavorites[fIdx].title
            updatedURL = sharedFavorites[fIdx].urlString
        } else {
            for sIdx in spaces.indices {
                if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                    tabSpaceID = spaces[sIdx].id
                    let previousHost = URLResolver.host(for: spaces[sIdx].tabs[tIdx].url)
                    if let title, !title.isEmpty, spaces[sIdx].tabs[tIdx].title != title {
                        spaces[sIdx].tabs[tIdx].title = title
                        if (spaces[sIdx].tabs[tIdx].isPinned || spaces[sIdx].tabs[tIdx].isFavorite)
                            && !spaces[sIdx].tabs[tIdx].canResetToPinnedURL {
                            spaces[sIdx].tabs[tIdx].pinnedTitle = title
                        }
                        didChange = true
                    }
                    if let urlString, !urlString.isEmpty, spaces[sIdx].tabs[tIdx].urlString != urlString {
                        spaces[sIdx].tabs[tIdx].urlString = urlString
                        didChange = true
                        didChangeURL = true
                        let nextHost = URLResolver.host(for: URL(string: urlString))
                        didChangeHost = (previousHost != nextHost)
                        if didChangeHost {
                            tabsAwaitingFaviconAfterHostChange.insert(tabID)
                        }
                    }
                    updatedTitle = spaces[sIdx].tabs[tIdx].title
                    updatedURL = spaces[sIdx].tabs[tIdx].urlString
                    break
                }
            }
        }
        if didChange {
            scheduleSave()
        }
        if let urlString, !urlString.isEmpty {
            // Clear stale translation state when tab navigates to another URL
            if case .translated = tabTranslationStates[tabID] {
                tabTranslationStates[tabID] = .idle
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
            recordHistory(
                title: updatedTitle ?? finalURL,
                urlString: finalURL,
                spaceID: tabSpaceID
            )
        }

        if didChangeURL, let finalURL = updatedURL, !finalURL.isEmpty {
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
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            var didChange = false
            if sharedFavorites[fIdx].faviconURLString != iconURLString {
                sharedFavorites[fIdx].faviconURLString = iconURLString
                didChange = true
            }
            let tab = sharedFavorites[fIdx]
            let currentHost = URLResolver.host(for: tab.url)
            let homeHost = URLResolver.host(for: tab.homeURL)
            if tab.pinnedFaviconURLString == nil || (currentHost != nil && currentHost == homeHost) {
                if sharedFavorites[fIdx].pinnedFaviconURLString != iconURLString {
                    sharedFavorites[fIdx].pinnedFaviconURLString = iconURLString
                    didChange = true
                }
            }
            if didChange {
                scheduleSave()
            }
            return
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                var didChange = false
                if spaces[sIdx].tabs[tIdx].faviconURLString != iconURLString {
                    spaces[sIdx].tabs[tIdx].faviconURLString = iconURLString
                    didChange = true
                }
                let tab = spaces[sIdx].tabs[tIdx]
                if tab.isPinned || tab.isFavorite {
                    let currentHost = URLResolver.host(for: tab.url)
                    let homeHost = URLResolver.host(for: tab.homeURL)
                    if tab.pinnedFaviconURLString == nil || (currentHost != nil && currentHost == homeHost) {
                        if spaces[sIdx].tabs[tIdx].pinnedFaviconURLString != iconURLString {
                            spaces[sIdx].tabs[tIdx].pinnedFaviconURLString = iconURLString
                            didChange = true
                        }
                    }
                }
                if didChange {
                    scheduleSave()
                }
                return
            }
        }
    }

    internal func clearTabFaviconIfUnreported(tabID: UUID) {
        guard tabsAwaitingFaviconAfterHostChange.remove(tabID) != nil else { return }
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            if sharedFavorites[fIdx].faviconURLString != nil {
                sharedFavorites[fIdx].faviconURLString = nil
                scheduleSave()
            }
            return
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                if spaces[sIdx].tabs[tIdx].faviconURLString != nil {
                    spaces[sIdx].tabs[tIdx].faviconURLString = nil
                    scheduleSave()
                }
                return
            }
        }
    }

}
