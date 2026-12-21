import Foundation

extension BrowserStore {
    // MARK: - Power & Memory Management (Public WebKit APIs)

    public var backgroundLoadedTabCount: Int {
        let currentID = activeTab?.id
        return loadedTabIDs.filter { $0 != currentID }.count
    }

    public func updatePowerSettings(_ mutate: (inout PowerSettings) -> Void) {
        let previousPauseMedia = powerSettings.pauseMediaInBackgroundTabs
        mutate(&powerSettings)
        scheduleSave()

        if previousPauseMedia != powerSettings.pauseMediaInBackgroundTabs {
            let currentID = activeTab?.id
            for (tabID, managed) in managedTabs {
                if tabID == currentID {
                    managed.setMediaPlaybackSuspended(false)
                } else if powerSettings.pauseMediaInBackgroundTabs && managed.isPlayingAudioNow() {
                    // Never cut off a tab that is making sound right now (background YouTube/music).
                    continue
                } else {
                    managed.setMediaPlaybackSuspended(powerSettings.pauseMediaInBackgroundTabs)
                }
            }
        }
    }

    /// Unloads every loaded background WebView except the currently active tab and tabs playing audio.
    @discardableResult
    public func sleepAllBackgroundTabs() -> Int {
        let currentID = activeTab?.id
        let targets = loadedTabIDs.filter { tabID in
            tabID != currentID && !(managedTabs[tabID]?.isPlayingAudioNow() ?? false)
        }
        for tabID in targets {
            unloadWebView(for: tabID)
        }
        if targets.isEmpty {
            showToast("No background tabs in memory")
        } else {
            showToast("Put \(targets.count) background tab\(targets.count == 1 ? "" : "s") to sleep")
        }
        return targets.count
    }

    /// Unloads background tabs that have been idle longer than `powerSettings.idleSleepMinutes`.
    /// When `respectPlayingMedia` is true, tabs actively playing audio/video are always kept awake,
    /// regardless of the background media suspension setting.
    @discardableResult
    public func sleepIdleBackgroundTabs(now: Date = Date(), respectPlayingMedia: Bool = true) async -> Int {
        let threshold = TimeInterval(max(1, powerSettings.idleSleepMinutes) * 60)
        let currentID = activeTab?.id

        var candidates: [UUID] = []
        for space in spaces {
            for tab in space.tabs {
                guard tab.id != currentID, loadedTabIDs.contains(tab.id) else { continue }
                if now.timeIntervalSince(tab.lastAccessedAt) >= threshold {
                    candidates.append(tab.id)
                }
            }
        }

        var sleptCount = 0
        for tabID in candidates {
            if respectPlayingMedia,
               let managed = managedTabs[tabID] {
                // A page already frozen by Deep Page Suspend is in the deepest power state and its
                // media state can no longer be observed (the query reports "not playing" for suspended
                // pages), so never escalate it to a full unload — that two-stage fall killed background
                // playback that the suspend step itself had frozen by mistake.
                if WebKitSPI.isSuspendedOrSuspending(managed.webView) {
                    continue
                }
                if await managed.isAudiblyPlaying() {
                    continue
                }
            }
            // Re-check active tab after async suspension point
            guard activeTab?.id != tabID, loadedTabIDs.contains(tabID) else { continue }
            unloadWebView(for: tabID)
            sleptCount += 1
        }
        return sleptCount
    }

    internal func sleepTabs(inSpaceID spaceID: UUID, preservingTabID: UUID?) {
        guard let space = spaces.first(where: { $0.id == spaceID }) else { return }
        for tab in space.tabs where tab.id != preservingTabID && loadedTabIDs.contains(tab.id) {
            // Tabs playing audio (e.g. YouTube in a hidden Space) are kept loaded and audible.
            if managedTabs[tab.id]?.isPlayingAudioNow() ?? false { continue }
            unloadWebView(for: tab.id)
        }
    }

    internal func touchLastAccessed(tabID: UUID, at date: Date) {
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                spaces[sIdx].tabs[tIdx].lastAccessedAt = date
                return
            }
        }
    }

    internal func startIdleSleepMonitor() {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { break }
                if self.powerSettings.autoSleepIdleTabs {
                    _ = await self.sleepIdleBackgroundTabs()
                }
            }
        }
    }

    // MARK: - Experimental WebKit SPI Controls & Diagnostics

    public var isSPISafeModeActive: Bool {
        _ = spiSafeModeRevision
        return WebKitSPI.isSafeModeActive
    }

    public var spiSafeModeReason: String? {
        _ = spiSafeModeRevision
        return WebKitSPI.safeModeReason
    }

    public func updateExperimentalSettings(_ mutate: (inout ExperimentalEngineSettings) -> Void) {
        mutate(&experimentalSettings)
        for managed in managedTabs.values {
            managed.applyExperimentalSettings(experimentalSettings)
        }
        scheduleSave()
    }

    public func resetSPISafeMode() {
        WebKitSPI.resetSafeMode()
        spiSafeModeRevision += 1
        for managed in managedTabs.values {
            managed.applyExperimentalSettings(experimentalSettings)
        }
        showToast("Safe Mode cleared — Private SPIs re-enabled")
    }

    public func toggleResourceOverlayHUD() {
        updateExperimentalSettings { $0.showResourceUsageOverlay.toggle() }
        showToast(experimentalSettings.showResourceUsageOverlay ? "WebKit Resource HUD ON" : "WebKit Resource HUD OFF")
    }

    public func toggleCompositingBordersHUD() {
        updateExperimentalSettings { $0.showCompositingBorders.toggle() }
        showToast(experimentalSettings.showCompositingBorders ? "Compositing Borders HUD ON" : "Compositing Borders HUD OFF")
    }

    public func activeTabDiagnostics() -> WebKitTabDiagnostics? {
        guard let tabID = activeTab?.id, let managed = managedTabs[tabID] else { return nil }
        return managed.spiDiagnostics()
    }

    @discardableResult
    public func suspendAllBackgroundTabsSPI() async -> Int {
        guard experimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else {
            showToast("Private SPIs disabled or in Safe Mode")
            return 0
        }
        let currentID = activeTab?.id
        var suspended = 0
        for (tabID, managed) in managedTabs where tabID != currentID {
            if await managed.isAudiblyPlaying() { continue }
            if await WebKitSPI.suspendPage(managed.webView) {
                suspended += 1
            }
        }
        showToast(suspended > 0 ? "Suspended \(suspended) background page\(suspended == 1 ? "" : "s") via SPI" : "No background pages suspended")
        return suspended
    }
}
