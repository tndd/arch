import Foundation

extension BrowserStore {
    // MARK: - Power & Memory Management (Public WebKit APIs)

    /// How long a tab still counts as audible after it was last observed playing audio.
    /// Playback has momentary silent valleys — buffering, ad breaks, track/video transitions —
    /// where both the SPI flag and the public playback state read "not playing" at the same
    /// instant. A snapshot-only check drops the exemption in exactly those moments and stops
    /// background YouTube/music, so the exemption is held for this long past the last observed
    /// sound to carry it across the valleys.
    internal static let audibleGraceInterval: TimeInterval = 120

    /// The unified "do not stop this tab" check used by every power-saving path: a tab is
    /// audible when it is playing audio now, or was observed playing within
    /// `audibleGraceInterval`. Probing a live tab records the observation, which is how stop
    /// paths entered between monitor ticks still feed the grace period.
    internal func isAudibleTab(_ tabID: UUID, now: Date = Date()) -> Bool {
        if let managed = managedTabs[tabID], managed.isPlayingAudioNow() {
            lastAudibleAtByTabID[tabID] = now
            return true
        }
        if let last = lastAudibleAtByTabID[tabID],
           now.timeIntervalSince(last) <= Self.audibleGraceInterval {
            return true
        }
        return false
    }

    /// Async variant for paths that can await: also consults the public media playback state
    /// (via `ManagedWebTab.isAudiblyPlaying`) and records a positive observation.
    internal func isAudibleTabAsync(_ tabID: UUID, now: Date = Date()) async -> Bool {
        if isAudibleTab(tabID, now: now) {
            return true
        }
        guard let managed = managedTabs[tabID] else { return false }
        if await managed.isAudiblyPlaying() {
            lastAudibleAtByTabID[tabID] = now
            return true
        }
        return false
    }

    /// Samples every loaded tab's audio state into `lastAudibleAtByTabID` and prunes entries
    /// that are unloaded or past the grace period. Runs on the existing 60-second monitor, so
    /// the grace material stays fresh without any new polling: one synchronous probe per
    /// loaded tab per tick.
    internal func sampleAudibleTabs(now: Date = Date()) {
        for (tabID, managed) in managedTabs where managed.isPlayingAudioNow() {
            lastAudibleAtByTabID[tabID] = now
        }
        lastAudibleAtByTabID = lastAudibleAtByTabID.filter { (tabID, last) in
            managedTabs[tabID] != nil && now.timeIntervalSince(last) <= Self.audibleGraceInterval
        }
    }

    /// Re-backgrounds the visible tab while the app is inactive. At resign-active time an
    /// audible visible tab is exempted from media suspension and Deep Page Suspend; without
    /// this, it would stay in that exempt state for as long as the app remains in the
    /// background, even long after playback ended. Once the tab is silent and the grace has
    /// expired, apply the backgrounding it skipped. `silentBackgroundedTabIDs` restricts the
    /// writes to the audible→silent transition only, so a tab that stays silent receives no
    /// per-minute writes (and nothing here persists state).
    internal func rebackgroundInactiveVisibleTabIfNeeded() {
        guard !isAppActive,
              let tabID = activeTab?.id,
              let managed = managedTabs[tabID],
              !silentBackgroundedTabIDs.contains(tabID) else { return }
        guard !isAudibleTab(tabID) else { return }
        if powerSettings.pauseMediaInBackgroundTabs {
            managed.setMediaPlaybackSuspended(true)
        }
        managed.setBackgroundPowerState(true, settings: experimentalSettings)
        silentBackgroundedTabIDs.insert(tabID)
    }

    public var backgroundLoadedTabCount: Int {
        let currentID = activeTab?.id
        return loadedTabIDs.filter { $0 != currentID }.count
    }

    public func updatePowerSettings(_ mutate: (inout PowerSettings) -> Void) {
        let previousPauseMedia = powerSettings.pauseMediaInBackgroundTabs
        mutate(&powerSettings)
        scheduleSave()

        if previousPauseMedia != powerSettings.pauseMediaInBackgroundTabs {
            sampleAudibleTabs()
            let currentID = activeTab?.id
            for (tabID, managed) in managedTabs {
                if tabID == currentID {
                    managed.setMediaPlaybackSuspended(false)
                } else if powerSettings.pauseMediaInBackgroundTabs && isAudibleTab(tabID) {
                    // Never cut off an audible tab (background YouTube/music), including one
                    // inside the grace period after its last observed sound.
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
        sampleAudibleTabs()
        let currentID = activeTab?.id
        let targets = loadedTabIDs.filter { tabID in
            tabID != currentID && !isAudibleTab(tabID)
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
        sampleAudibleTabs(now: now)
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
                if await isAudibleTabAsync(tabID, now: now) {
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
        sampleAudibleTabs()
        for tab in space.tabs where tab.id != preservingTabID && loadedTabIDs.contains(tab.id) {
            // Audible tabs (e.g. YouTube in a hidden Space), including tabs inside the grace
            // period after their last observed sound, are kept loaded and audible.
            if isAudibleTab(tab.id) { continue }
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
                // Sampling runs even when idle auto-sleep is off: it is the supply that keeps
                // the audible grace period fed for every other stop path, and it drives the
                // re-backgrounding of the visible tab while the app is inactive.
                self.sampleAudibleTabs()
                self.rebackgroundInactiveVisibleTabIfNeeded()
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
        sampleAudibleTabs()
        let currentID = activeTab?.id
        var suspended = 0
        for (tabID, managed) in managedTabs where tabID != currentID {
            if await isAudibleTabAsync(tabID) { continue }
            if await WebKitSPI.suspendPage(managed.webView) {
                suspended += 1
            }
        }
        showToast(suspended > 0 ? "Suspended \(suspended) background page\(suspended == 1 ? "" : "s") via SPI" : "No background pages suspended")
        return suspended
    }
}
