import Foundation
@preconcurrency import WebKit

extension BrowserStore {
    // MARK: - Lightweight DataStore Warmup (Zero WebContent / Zero Network, #99)

    /// Spins up the persistent `WKWebsiteDataStore(forIdentifier:)` networking & IndexedDB storage
    /// daemons at app launch without spawning any `WKWebView` or `WebContent` process (so it stays
    /// safe even in macOS Low Power Mode when favorite tab prewarming is skipped). Eliminates the
    /// cold-start SQLite/WAL open latency that caused client-side JS timeouts on heavy SPAs like Muse (#99).
    internal func warmActiveWebsiteDataStores() {
        var profileIDs: [UUID] = [favoritesProfileID]
        let activeID = activeSpace.profileID
        if !profileIDs.contains(activeID) {
            profileIDs.append(activeID)
        }
        for id in profileIDs {
            let store = WKWebsiteDataStore(forIdentifier: id)
            store.httpCookieStore.getAllCookies { _ in }
            store.fetchDataRecords(ofTypes: [WKWebsiteDataTypeIndexedDBDatabases]) { _ in }
        }
    }
    // MARK: - Power & Memory Management (Public WebKit APIs)

    /// How long a tab still counts as audible after it was last observed playing audio.
    /// Playback has momentary silent valleys — buffering, ad breaks, track/video transitions —
    /// where both the SPI flag and the public playback state read "not playing" at the same
    /// instant. A snapshot-only check drops the exemption in exactly those moments and stops
    /// background YouTube/music, so the exemption is held for this long past the last observed
    /// sound to carry it across the valleys.
    internal static let audibleGraceInterval: TimeInterval = 120

    /// The unified "do not stop this tab" check used by every power-saving path: a tab is
    /// audible when it is NOT user-muted AND (playing audio now, or observed playing within
    /// `audibleGraceInterval`). Muted tabs are intentionally ineligible for audible exemption
    /// so muted background media can still sleep/suspend to save battery (#82).
    internal func isAudibleTab(_ tabID: UUID, now: Date = Date()) -> Bool {
        if mutedTabIDs.contains(tabID) {
            return false
        }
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
        if mutedTabIDs.contains(tabID) {
            return false
        }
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

    // MARK: - Per-Tab Audio Indicator & One-Click Mute (#82)

    public func isTabMuted(_ tabID: UUID) -> Bool {
        mutedTabIDs.contains(tabID)
    }

    public func isTabPlayingAudio(_ tabID: UUID) -> Bool {
        guard loadedTabIDs.contains(tabID) else { return false }
        return managedTabs[tabID]?.runtime.isPlayingAudio ?? false
    }

    public func setTabMuted(_ tabID: UUID, muted: Bool) {
        if muted {
            mutedTabIDs.insert(tabID)
            // Muting drops the audible power-saving exemption immediately so backgrounded
            // muted tabs don't keep the CPU/GPU awake (#82).
            lastAudibleAtByTabID.removeValue(forKey: tabID)
        } else {
            mutedTabIDs.remove(tabID)
        }
        managedTabs[tabID]?.setAudioMuted(muted)
        triggerTabPulse(tabID)
        logBehavior(muted ? "tabMuted" : "tabUnmuted", tabID: tabID, spaceID: spaceID(ofTab: tabID))
    }

    public func toggleMuteTab(_ tabID: UUID) {
        let nextMuted = !mutedTabIDs.contains(tabID)
        setTabMuted(tabID, muted: nextMuted)
        showToast(nextMuted ? "タブをミュートしました" : "タブのミュートを解除しました")
    }

    public func toggleMuteActiveTab() {
        guard let id = activeTab?.id else { return }
        toggleMuteTab(id)
    }

    internal func handleTabAudioStateChanged(tabID: UUID, isPlaying: Bool) {
        guard !mutedTabIDs.contains(tabID) else { return }
        if isPlaying {
            lastAudibleAtByTabID[tabID] = Date()
        }
    }

    /// Samples every loaded tab's audio state into `lastAudibleAtByTabID` and prunes entries
    /// that are unloaded or past the grace period. Runs on the existing 60-second monitor, so
    /// the grace material stays fresh without any new polling: one synchronous probe per
    /// loaded tab per tick.
    internal func sampleAudibleTabs(now: Date = Date()) {
        var currentlyAudible: Set<UUID> = []
        for (tabID, managed) in managedTabs {
            let rawPlaying = WebKitSPI.isPlayingAudio(managed.webView)
            if managed.runtime.isPlayingAudio != rawPlaying {
                managed.runtime.isPlayingAudio = rawPlaying
            }
            if rawPlaying && !mutedTabIDs.contains(tabID) {
                lastAudibleAtByTabID[tabID] = now
                currentlyAudible.insert(tabID)
            }
        }
        lastAudibleAtByTabID = lastAudibleAtByTabID.filter { (tabID, last) in
            managedTabs[tabID] != nil
                && !mutedTabIDs.contains(tabID)
                && now.timeIntervalSince(last) <= Self.audibleGraceInterval
        }
        // Behavior log: record audio start/stop as transitions against the previous
        // sample only, so a tab that keeps playing costs no repeated writes.
        for tabID in currentlyAudible.subtracting(audibleSnapshotTabIDs) {
            let tab = tabForLog(tabID)
            logBehavior("audioStarted", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in audibleSnapshotTabIDs.subtracting(currentlyAudible) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("audioStopped", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        audibleSnapshotTabIDs = currentlyAudible
        sampleSleepDisablers()
    }

    /// Samples which tabs currently hold a WebKit sleep disabler (`_hasSleepDisabler`)
    /// and logs acquire/release transitions. Runs inside the existing 60-second
    /// sampling, so no new polling is added. This is the evidence per-app energy data
    /// cannot provide: which tab was keeping the Mac awake, and when.
    internal func sampleSleepDisablers() {
        guard experimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return }
        var current: Set<UUID> = []
        for (tabID, managed) in managedTabs where managed.hasSleepDisablerNow() {
            current.insert(tabID)
        }
        for tabID in current.subtracting(sleepDisablerSnapshotTabIDs) {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerAcquired", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in sleepDisablerSnapshotTabIDs.subtracting(current) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerReleased", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        sleepDisablerSnapshotTabIDs = current
    }

    /// Re-backgrounds the visible tab while the app is inactive. At resign-active time an
    /// audible visible tab is exempted from media suspension and Deep Page Suspend; without
    /// this, it would stay in that exempt state for as long as the app remains in the
    /// background, even long after playback ended. Once the tab is silent and the grace has
    /// expired, apply the backgrounding it skipped. `silentBackgroundedTabIDs` restricts the
    /// writes to the audible→silent transition only, so a tab that stays silent receives no
    /// per-minute writes (and nothing here persists state).
    /// Staged intermediate power gear: background silent tabs idle for 5+ minutes get CSS/Web
    /// animations frozen even on AC power (instant resume, zero reload, saves GPU/CPU before the 20m unload).
    internal static let stagedAnimationFreezeIdleInterval: TimeInterval = 5 * 60

    public var effectiveExperimentalSettings: ExperimentalEngineSettings {
        guard powerSettings.adaptiveBatteryPowerSaving else {
            return experimentalSettings
        }
        return systemPowerProfile.effectiveExperimentalSettings(from: experimentalSettings)
    }

    public var effectiveMaxAutoPrewarmFavoriteCount: Int {
        guard powerSettings.adaptiveBatteryPowerSaving else {
            return Self.maxAutoPrewarmFavoriteCount
        }
        return systemPowerProfile.effectiveMaxAutoPrewarmFavoriteCount(base: Self.maxAutoPrewarmFavoriteCount)
    }

    public var effectiveMaxRetainedHiddenWebViews: Int {
        guard powerSettings.adaptiveBatteryPowerSaving else {
            return OpaqueWebHostNSView.maxRetainedHiddenWebViews
        }
        return systemPowerProfile.effectiveMaxRetainedHiddenWebViews(base: OpaqueWebHostNSView.maxRetainedHiddenWebViews)
    }

    internal func startSystemPowerMonitor() {
        systemPowerProfile = SystemPowerProfile.current()
        systemPowerMonitor = SystemPowerMonitor { [weak self] profile in
            self?.applySystemPowerProfile(profile)
        }
    }

    /// Applies a new macOS power/thermal profile (from `SystemPowerMonitor` or unit tests),
    /// dynamically stepping WebKit power settings up or down without discarding loaded tabs.
    public func applySystemPowerProfile(_ profile: SystemPowerProfile) {
        guard systemPowerProfile != profile else { return }
        systemPowerProfile = profile
        logBehavior("powerProfileChanged", detail: profile.localizedSummary)
        applyEffectiveExperimentalSettingsToAllTabs()
        if effectiveMaxAutoPrewarmFavoriteCount == 0 {
            cancelFavoritePrewarm()
        }
    }

    internal func applyEffectiveExperimentalSettingsToAllTabs() {
        let effective = effectiveExperimentalSettings
        let currentID = activeTab?.id
        for (tabID, managed) in managedTabs {
            managed.applyExperimentalSettings(effective)
            if tabID != backgroundVideoID && (tabID != currentID || !isBrowserForegroundVisible) {
                managed.setBackgroundPowerState(true, settings: tabID == currentID ? inactiveWindowSettings : effective, isAudible: isAudibleTab(tabID))
            }
        }
    }

    /// Freezes CSS/Web animations on non-audible background tabs that have been idle for at least
    /// `stagedAnimationFreezeIdleInterval` (5m) — an intermediate power gear that wakes instantaneously
    /// when the tab is re-selected.
    @discardableResult
    public func freezeStaleBackgroundTabAnimationsIfNeeded(now: Date = Date()) -> Int {
        let effective = effectiveExperimentalSettings
        guard effective.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return 0 }
        let currentID = activeTab?.id
        var freezeSettings = effective
        freezeSettings.enableBackgroundAnimationFreeze = true

        var frozenCount = 0
        for (tabID, managed) in managedTabs where tabID != currentID {
            guard tabID != backgroundVideoID, !stagedAnimationFrozenTabIDs.contains(tabID),
                  managed.hasSettledInitialLoad,
                  !isAudibleTab(tabID, now: now),
                  let tab = tab(withID: tabID),
                  now.timeIntervalSince(tab.lastAccessedAt) >= Self.stagedAnimationFreezeIdleInterval else {
                continue
            }
            managed.setBackgroundPowerState(true, settings: freezeSettings, isAudible: false)
            stagedAnimationFrozenTabIDs.insert(tabID)
            frozenCount += 1
        }
        return frozenCount
    }

    internal func rebackgroundInactiveVisibleTabIfNeeded() {
        guard !isBrowserForegroundVisible,
              let tabID = activeTab?.id,
              let managed = managedTabs[tabID],
              !silentBackgroundedTabIDs.contains(tabID) else { return }
        guard !isAudibleTab(tabID) else { return }
        if powerSettings.pauseMediaInBackgroundTabs {
            managed.setMediaPlaybackSuspended(true)
        }
        managed.setBackgroundPowerState(true, settings: inactiveWindowSettings)
        silentBackgroundedTabIDs.insert(tabID)
    }

    public var backgroundLoadedTabCount: Int {
        let currentID = activeTab?.id
        return loadedTabIDs.filter { $0 != currentID }.count
    }

    public func updatePowerSettings(_ mutate: (inout PowerSettings) -> Void) {
        let previousPauseMedia = powerSettings.pauseMediaInBackgroundTabs
        let previousPrewarmFavorites = powerSettings.prewarmFavoriteTabs
        let previousAdaptive = powerSettings.adaptiveBatteryPowerSaving
        let previousBehaviorLog = powerSettings.behaviorLogEnabled
        mutate(&powerSettings)
        scheduleSave()

        if previousBehaviorLog != powerSettings.behaviorLogEnabled {
            if !powerSettings.behaviorLogEnabled { stopResponseTiming() }
            syncHangWatchdogState()
        }

        if previousAdaptive != powerSettings.adaptiveBatteryPowerSaving {
            applyEffectiveExperimentalSettingsToAllTabs()
            if effectiveMaxAutoPrewarmFavoriteCount == 0 {
                cancelFavoritePrewarm()
            }
        }

        if previousPrewarmFavorites != powerSettings.prewarmFavoriteTabs {
            if powerSettings.prewarmFavoriteTabs {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(250))
            } else {
                cancelFavoritePrewarm()
            }
        }

        if previousPauseMedia != powerSettings.pauseMediaInBackgroundTabs {
            logBehavior("powerDecision", detail: powerSettings.pauseMediaInBackgroundTabs ? "pauseMediaEnabled" : "pauseMediaDisabled")
            sampleAudibleTabs()
            let currentID = activeTab?.id
            for (tabID, managed) in managedTabs {
                if tabID == currentID || tabID == backgroundVideoID {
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
            tabID != currentID && tabID != backgroundVideoID && !isAudibleTab(tabID)
        }
        for tabID in targets {
            unloadWebView(for: tabID, reason: "manualSleepAll")
        }
        if targets.isEmpty {
            showToast(L10n.string("toast.noBackgroundTabs"))
        } else {
            showToast(L10n.format("toast.sleptBackgroundTabs", targets.count))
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
        if !powerSettings.excludeFavoritesFromIdleSleep {
            for tab in sharedFavorites {
                guard tab.id != currentID, loadedTabIDs.contains(tab.id) else { continue }
                if now.timeIntervalSince(tab.lastAccessedAt) >= threshold {
                    candidates.append(tab.id)
                }
            }
        }
        for space in spaces {
            for tab in space.tabs {
                guard tab.id != currentID, loadedTabIDs.contains(tab.id) else { continue }
                if powerSettings.excludeFavoritesFromIdleSleep && tab.isFavorite {
                    continue
                }
                if now.timeIntervalSince(tab.lastAccessedAt) >= threshold {
                    candidates.append(tab.id)
                }
            }
        }

        var sleptCount = 0
        for tabID in candidates where tabID != backgroundVideoID {
            if respectPlayingMedia,
               let managed = managedTabs[tabID] {
                // A page already frozen by Deep Page Suspend is in the deepest power state and its
                // media state can no longer be observed (the query reports "not playing" for suspended
                // pages), so never escalate it to a full unload — that two-stage fall killed background
                // playback that the suspend step itself had frozen by mistake.
                if WebKitSPI.isSuspendedOrSuspending(managed.webView) {
                    // Log a kept-awake decision once per tab (the monitor re-evaluates
                    // every minute; `powerKeptLoggedTabIDs` suppresses the repeats).
                    if powerKeptLoggedTabIDs.insert(tabID).inserted {
                        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "idleKeptDeepSuspended")
                    }
                    continue
                }
                if await isAudibleTabAsync(tabID, now: now) {
                    if powerKeptLoggedTabIDs.insert(tabID).inserted {
                        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "idleKeptAudible")
                    }
                    continue
                }
            }
            // Re-check active tab after async suspension point
            guard !Task.isCancelled, !stoppedTabsForWindowClose,
                  activeTab?.id != tabID, backgroundVideoID != tabID, loadedTabIDs.contains(tabID),
                  let latest = tabForLog(tabID),
                  !(latest.isFavorite && powerSettings.excludeFavoritesFromIdleSleep),
                  now.timeIntervalSince(latest.lastAccessedAt) >= Double(max(1, powerSettings.idleSleepMinutes)) * 60
            else { continue }
            unloadWebView(for: tabID, reason: "idleSleep")
            sleptCount += 1
        }
        return sleptCount
    }

    // MARK: - Favorite Grid Prewarm (Arc-style Instant Switch)

    public static let maxAutoPrewarmFavoriteCount = 6

    internal func cancelFavoritePrewarm() {
        favoritePrewarmTask?.cancel()
        favoritePrewarmTask = nil
        prewarmingFavoriteTabIDs.removeAll()
    }

    internal func scheduleFavoritePrewarmIfNeeded(initialDelay: Duration = .milliseconds(350)) {
        guard allowsAutomaticFavoritePrewarm,
              powerSettings.prewarmFavoriteTabs,
              !stoppedTabsForWindowClose,
              effectiveMaxAutoPrewarmFavoriteCount > 0,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            return
        }
        let targetSpaceID = activeSpaceID
        favoritePrewarmTask?.cancel()
        favoritePrewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: initialDelay)
            guard !Task.isCancelled, let self else { return }
            await self.prewarmFavoriteTabs(inSpaceID: targetSpaceID, requireOpenWindow: true)
        }
    }

    /// Sequentially prewarms unloaded tabs in the cross-Space shared Favorites grid behind
    /// the visible canvas so clicking any grid tile from any Space opens instantaneously.
    /// Background media is muted during prewarm so sites like YouTube never play audio until selected.
    @discardableResult
    public func prewarmFavoriteTabs(
        inSpaceID spaceID: UUID? = nil,
        maxCount: Int? = nil,
        perTabTimeout: Duration = .milliseconds(4500),
        interTabCooldown: Duration = .milliseconds(250),
        requireOpenWindow: Bool = false
    ) async -> Int {
        let defaultCap = requireOpenWindow ? effectiveMaxAutoPrewarmFavoriteCount : Self.maxAutoPrewarmFavoriteCount
        let resolvedMaxCount = maxCount ?? defaultCap
        guard powerSettings.prewarmFavoriteTabs, !stoppedTabsForWindowClose, resolvedMaxCount > 0 else { return 0 }
        if requireOpenWindow && openMainWindowCount == 0 {
            return 0
        }
        let resolvedSpaceID = spaceID ?? activeSpaceID
        guard let space = spaces.first(where: { $0.id == resolvedSpaceID && !$0.isArchived }) else {
            return 0
        }

        let candidates = sharedFavorites
            .filter { $0.url != nil && !loadedTabIDs.contains($0.id) && $0.id != activeTab?.id }
            .prefix(max(0, resolvedMaxCount))

        var prewarmedCount = 0
        for tab in candidates {
            guard !Task.isCancelled,
                  powerSettings.prewarmFavoriteTabs,
                  !stoppedTabsForWindowClose else {
                break
            }
            if requireOpenWindow && (ProcessInfo.processInfo.isLowPowerModeEnabled || effectiveMaxAutoPrewarmFavoriteCount == 0) {
                break
            }
            guard !loadedTabIDs.contains(tab.id),
                  let liveTab = sharedFavorites.first(where: { $0.id == tab.id }) else {
                continue
            }

            prewarmingFavoriteTabIDs.insert(liveTab.id)
            let managed = ensureManagedTab(for: liveTab, in: space)
            // Keep prewarming tabs silent until the user explicitly switches to them.
            if activeTab?.id != liveTab.id {
                managed.setMediaPlaybackSuspended(true)
            }
            prewarmedCount += 1

            let deadline = ContinuousClock.now + perTabTimeout
            // Wait for `hasSettledInitialLoad` (didFinish / didFail), NOT early `contentReadyTabIDs`
            // (which fires 120ms after didCommit), so heavy SPAs like Muse aren't hidden and
            // timer-throttled mid-bootstrap causing client-side "timed out" errors (#90).
            while !Task.isCancelled
                && !managed.hasSettledInitialLoad
                && activeTab?.id != liveTab.id
                && loadedTabIDs.contains(liveTab.id)
                && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(80))
            }

            prewarmingFavoriteTabIDs.remove(liveTab.id)

            // Once settled (or timed out), park in background power state if still unselected.
            // Skip immediate Deep Page Suspend and animation freeze during prewarm so heavy SPAs
            // (e.g. Muse #64, #90) finish client-side fetch/WebSocket hydration cleanly.
            if activeTab?.id != liveTab.id, loadedTabIDs.contains(liveTab.id) {
                silentBackgroundedTabIDs.insert(liveTab.id)
                var prewarmParkSettings = effectiveExperimentalSettings
                prewarmParkSettings.enableBackgroundAnimationFreeze = false
                managed.setBackgroundPowerState(
                    true,
                    settings: prewarmParkSettings,
                    isAudible: false,
                    allowDeepPageSuspend: false
                )
            }

            if interTabCooldown > .zero {
                try? await Task.sleep(for: interTabCooldown)
            }
        }
        return prewarmedCount
    }

    internal func sleepTabs(inSpaceID spaceID: UUID, preservingTabID: UUID?) {
        guard let space = spaces.first(where: { $0.id == spaceID }) else { return }
        sampleAudibleTabs()
        for tab in space.tabs where tab.id != preservingTabID && loadedTabIDs.contains(tab.id) {
            // Audible tabs (e.g. YouTube in a hidden Space), including tabs inside the grace
            // period after their last observed sound, are kept loaded and audible.
            if tab.id == backgroundVideoID || isAudibleTab(tab.id) {
                logBehavior("powerDecision", tabID: tab.id, spaceID: spaceID, detail: "spaceSwitchKeptAudible")
                continue
            }
            unloadWebView(for: tab.id, reason: "spaceSwitchSleep")
        }
    }

    internal func touchLastAccessed(tabID: UUID, at date: Date) {
        // Being touched means the tab is in use again, so a future idle-sleep decision
        // that keeps it awake is a fresh decision worth logging again.
        powerKeptLoggedTabIDs.remove(tabID)
        mutateTab(tabID) { tab, _ in
            tab.lastAccessedAt = date
        }
    }

    public var isIdleSleepMonitorRunning: Bool {
        idleSleepMonitorTask != nil
    }

    /// Starts the coalesced 60s monitor only while at least one WebView is loaded and the app
    /// is not in the last-window-closed stopped state, allowing macOS App Nap when idle.
    internal func syncIdleSleepMonitorState() {
        guard allowsAutomaticFavoritePrewarm else { return }
        if !loadedTabIDs.isEmpty && !stoppedTabsForWindowClose {
            if idleSleepMonitorTask == nil {
                startIdleSleepMonitor()
            }
        } else {
            stopIdleSleepMonitor()
        }
    }

    internal func stopIdleSleepMonitor() {
        idleSleepMonitorTask?.cancel()
        idleSleepMonitorTask = nil
    }

    internal func startIdleSleepMonitor() {
        idleSleepMonitorTask?.cancel()
        idleSleepMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // 10s tolerance enables macOS timer coalescing so idle CPU wakeups align with system ticks.
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                guard !Task.isCancelled, let self else { break }
                guard !self.loadedTabIDs.isEmpty, !self.stoppedTabsForWindowClose else {
                    self.idleSleepMonitorTask = nil
                    break
                }
                // Sampling runs even when idle auto-sleep is off: it is the supply that keeps
                // the audible grace period fed for every other stop path, and it drives the
                // re-backgrounding of the visible tab while the app is inactive.
                self.sampleAudibleTabs()
                self.rebackgroundInactiveVisibleTabIfNeeded()
                _ = self.freezeStaleBackgroundTabAnimationsIfNeeded()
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
        applyEffectiveExperimentalSettingsToAllTabs()
        scheduleSave()
    }

    public func resetSPISafeMode() {
        WebKitSPI.resetSafeMode()
        spiSafeModeRevision += 1
        applyEffectiveExperimentalSettingsToAllTabs()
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
