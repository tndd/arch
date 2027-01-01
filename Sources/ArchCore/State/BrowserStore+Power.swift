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

    /// Re-backgrounds the visible tab while the app is inactive. At resign-active time an
    /// audible visible tab is exempted from media suspension and Deep Page Suspend; without
    /// this, it would stay in that exempt state for as long as the app remains in the
    /// background, even long after playback ended. Once the tab is silent and the grace has
    /// expired, apply the backgrounding it skipped. `isSilentlyBackgrounded` restricts the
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

    /// 低電力モードでは自動の暖気を止め、「常に暖気」のタイルとホバー時だけを暖気する (#173)。
    /// 本体が高温のときはそれらも止め、適応型省電力がオフなら制限しない。
    public var prewarmsOnlyExplicitTiles: Bool {
        powerSettings.adaptiveBatteryPowerSaving
            && systemPowerProfile.isLowPowerMode
            && !systemPowerProfile.isUnderThermalPressure
    }

    /// 事前読み込みがオンなのに、起動時の暖気の対象が 1 件もない理由。対象がある場合は nil。
    public var startupPrewarmBlocker: StartupPrewarmBlocker? {
        guard powerSettings.prewarmFavoriteTabs, !sharedFavorites.isEmpty else { return nil }
        if sharedFavorites.allSatisfy({ $0.resolvedWarmupPolicy == .off }) { return .allTilesOff }
        if prewarmsOnlyExplicitTiles {
            return sharedFavorites.contains { $0.resolvedWarmupPolicy == .always } ? nil : .lowPowerWithoutAlwaysTile
        }
        return effectiveMaxAutoPrewarmFavoriteCount == 0 ? .thermalPressure : nil
    }

    /// 同時に読み込む暖気タイルの数。バッテリー駆動・低電力・高温のときは控える。
    public var favoritePrewarmConcurrency: Int {
        guard powerSettings.adaptiveBatteryPowerSaving else { return 3 }
        return systemPowerProfile.powerSource == .battery || systemPowerProfile.isConstrainedPower ? 2 : 3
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
        systemPowerMonitor = SystemPowerMonitor(
            onChange: { [weak self] profile in
                self?.applySystemPowerProfile(profile)
            },
            onMemoryPressure: { [weak self] level in
                self?.handleMemoryPressure(level: level)
            }
        )
    }

    /// Applies a new macOS power/thermal profile (from `SystemPowerMonitor` or unit tests),
    /// dynamically stepping WebKit power settings up or down without discarding loaded or
    /// warm-frozen tabs (dropping already-frozen tabs only forces an expensive cold reload later).
    public func applySystemPowerProfile(_ profile: SystemPowerProfile) {
        guard systemPowerProfile != profile else { return }
        systemPowerProfile = profile
        if profile.isConstrainedPower { history.cancelPreparation() }
        logBehavior("powerProfileChanged", detail: profile.localizedSummary)
        applyEffectiveExperimentalSettingsToAllTabs()
        if effectiveMaxAutoPrewarmFavoriteCount == 0 {
            cancelFavoritePrewarm()
            if profile.isUnderThermalPressure { cancelHoverPrewarm() }
            if prewarmsOnlyExplicitTiles { scheduleFavoritePrewarmIfNeeded() }
        }
    }

    internal func applyEffectiveExperimentalSettingsToAllTabs() {
        let effective = effectiveExperimentalSettings
        let visibleIDs = visibleTabIDs
        for (tabID, managed) in managedTabs {
            // すでに Warm-and-Freeze で完全凍結済みのタイルは不要に起こさずそのまま維持する (#162)。
            if warmFrozenTabIDs.contains(tabID), !visibleIDs.contains(tabID) {
                continue
            }
            managed.applyExperimentalSettings(effective)
            if tabID != backgroundVideoID && (!visibleIDs.contains(tabID) || !isBrowserForegroundVisible) {
                managed.setBackgroundPowerState(true, settings: visibleIDs.contains(tabID) ? inactiveWindowSettings : effective, isAudible: isAudibleTab(tabID))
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
        let visibleIDs = visibleTabIDs
        var freezeSettings = effective
        freezeSettings.enableBackgroundAnimationFreeze = true

        var frozenCount = 0
        for (tabID, managed) in managedTabs where !visibleIDs.contains(tabID) {
            guard tabID != backgroundVideoID, !tabActivity[tabID].isAnimationFrozen,
                  !warmFrozenTabIDs.contains(tabID), !prewarmingFavoriteTabIDs.contains(tabID),
                  managed.hasSettledInitialLoad,
                  !isAudibleTab(tabID, now: now),
                  let tab = tab(withID: tabID),
                  now.timeIntervalSince(tab.lastAccessedAt) >= Self.stagedAnimationFreezeIdleInterval else {
                continue
            }
            managed.setBackgroundPowerState(true, settings: freezeSettings, isAudible: false)
            tabActivity[tabID].isAnimationFrozen = true
            frozenCount += 1
        }
        return frozenCount
    }

    internal func rebackgroundInactiveVisibleTabIfNeeded() {
        guard !isBrowserForegroundVisible else { return }
        for tabID in visibleTabIDs {
            guard let managed = managedTabs[tabID],
                  !tabActivity[tabID].isSilentlyBackgrounded, !isAudibleTab(tabID) else { continue }
            if powerSettings.pauseMediaInBackgroundTabs {
                managed.setMediaPlaybackSuspended(true)
            }
            managed.setBackgroundPowerState(true, settings: inactiveWindowSettings)
            tabActivity[tabID].isSilentlyBackgrounded = true
        }
    }

    public var backgroundLoadedTabCount: Int {
        let visibleIDs = visibleTabIDs
        return loadedTabIDs.filter { !visibleIDs.contains($0) }.count
    }

    public func updatePowerSettings(_ mutate: (inout PowerSettings) -> Void) {
        let previousPauseMedia = powerSettings.pauseMediaInBackgroundTabs
        let previousPrewarmFavorites = powerSettings.prewarmFavoriteTabs
        let previousFreezePrewarmed = powerSettings.freezePrewarmedFavorites
        let previousHoverPrewarm = powerSettings.hoverPrewarmFavorites
        let previousAdaptive = powerSettings.adaptiveBatteryPowerSaving
        let previousBehaviorLog = powerSettings.behaviorLogEnabled
        let previousArchiveHours = powerSettings.flowArchiveHours
        mutate(&powerSettings)
        if previousArchiveHours == 0, powerSettings.flowArchiveHours > 0 {
            powerSettings.flowArchiveSince = Date()
        }
        scheduleSave()

        if previousBehaviorLog != powerSettings.behaviorLogEnabled {
            if !powerSettings.behaviorLogEnabled { stopResponseTiming() }
            syncHangWatchdogState()
        }

        if previousAdaptive != powerSettings.adaptiveBatteryPowerSaving {
            applyEffectiveExperimentalSettingsToAllTabs()
            if effectiveMaxAutoPrewarmFavoriteCount == 0 {
                cancelFavoritePrewarm()
                cancelHoverPrewarm()
            }
        }

        if previousPrewarmFavorites != powerSettings.prewarmFavoriteTabs {
            if powerSettings.prewarmFavoriteTabs {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(250))
            } else {
                cancelFavoritePrewarm()
            }
        }

        if previousHoverPrewarm != powerSettings.hoverPrewarmFavorites, !powerSettings.hoverPrewarmFavorites {
            cancelHoverPrewarm()
        }

        if previousFreezePrewarmed != powerSettings.freezePrewarmedFavorites {
            if powerSettings.freezePrewarmedFavorites {
                Task { @MainActor [weak self] in
                    _ = await self?.refreezeIdleFavoriteTabsIfNeeded()
                }
            } else {
                let frozen = Array(warmFrozenTabIDs)
                warmFrozenTabIDs.removeAll()
                let effective = effectiveExperimentalSettings
                for tabID in frozen {
                    guard let managed = managedTabs[tabID] else { continue }
                    if WebKitSPI.isSuspendedOrSuspending(managed.webView) {
                        WebKitSPI.ensureResumed(managed.webView) { [weak self, weak managed] in
                            guard let self, let managed, self.managedTabs[tabID] === managed,
                                  !self.isTabVisible(tabID), self.backgroundVideoID != tabID else { return }
                            managed.setBackgroundPowerState(true, settings: effective, isAudible: false, allowDeepPageSuspend: false)
                        }
                    }
                }
            }
        }

        if previousPauseMedia != powerSettings.pauseMediaInBackgroundTabs {
            logBehavior("powerDecision", detail: powerSettings.pauseMediaInBackgroundTabs ? "pauseMediaEnabled" : "pauseMediaDisabled")
            sampleAudibleTabs()
            let visibleIDs = visibleTabIDs
            for (tabID, managed) in managedTabs {
                if visibleIDs.contains(tabID) || tabID == backgroundVideoID {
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
        let visibleIDs = visibleTabIDs
        let targets = loadedTabIDs.filter { tabID in
            !visibleIDs.contains(tabID) && tabID != backgroundVideoID && !isAudibleTab(tabID)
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
        let visibleIDs = visibleTabIDs

        var candidates: [UUID] = []
        if !powerSettings.excludeFavoritesFromIdleSleep {
            for tab in sharedFavorites {
                guard !visibleIDs.contains(tab.id), loadedTabIDs.contains(tab.id) else { continue }
                if now.timeIntervalSince(tab.lastAccessedAt) >= threshold {
                    candidates.append(tab.id)
                }
            }
        }
        for space in spaces {
            for tab in space.tabs {
                guard !visibleIDs.contains(tab.id), loadedTabIDs.contains(tab.id) else { continue }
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
                // ただし Warm-and-Freeze で明示的に無音確認後に凍結したタイルは、`excludeFavoritesFromIdleSleep == false`
                // の場合にユーザーの休止設定を尊重して解放対象とする (#162)。
                if !warmFrozenTabIDs.contains(tabID), WebKitSPI.isSuspendedOrSuspending(managed.webView) {
                    // Log a kept-awake decision once per tab (the monitor re-evaluates
                    // every minute; `hasLoggedPowerKeep` suppresses the repeats).
                    if !tabActivity[tabID].hasLoggedPowerKeep {
                        tabActivity[tabID].hasLoggedPowerKeep = true
                        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "idleKeptDeepSuspended")
                    }
                    continue
                }
                if !warmFrozenTabIDs.contains(tabID), await isAudibleTabAsync(tabID, now: now) {
                    if !tabActivity[tabID].hasLoggedPowerKeep {
                        tabActivity[tabID].hasLoggedPowerKeep = true
                        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "idleKeptAudible")
                    }
                    continue
                }
            }
            // Re-check active tab after async suspension point
            guard !Task.isCancelled, !stoppedTabsForWindowClose,
                  !isTabVisible(tabID), backgroundVideoID != tabID, loadedTabIDs.contains(tabID),
                  let latest = tabForLog(tabID),
                  !(latest.isFavorite && powerSettings.excludeFavoritesFromIdleSleep),
                  now.timeIntervalSince(latest.lastAccessedAt) >= Double(max(1, powerSettings.idleSleepMinutes)) * 60
            else { continue }
            unloadWebView(for: tabID, reason: "idleSleep")
            sleptCount += 1
        }
        return sleptCount
    }

    // MARK: - Favorite Grid Prewarm & Warm-and-Freeze (Arc-style Instant Switch, #162)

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
        tabActivity[tabID].hasLoggedPowerKeep = false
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
                _ = await self.refreezeIdleFavoriteTabsIfNeeded()
                self.archiveStaleFlowTabs()
                if self.powerSettings.autoSleepIdleTabs {
                    _ = await self.sleepIdleBackgroundTabs()
                }
            }
        }
    }
}
