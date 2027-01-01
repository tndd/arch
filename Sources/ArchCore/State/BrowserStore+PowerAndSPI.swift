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
            tabActivity[tabID].lastAudibleAt = now
            return true
        }
        if let last = tabActivity[tabID].lastAudibleAt,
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
            tabActivity[tabID].lastAudibleAt = now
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
            tabActivity[tabID].lastAudibleAt = nil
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
            tabActivity[tabID].lastAudibleAt = Date()
        }
    }

    /// Samples every loaded tab's audio state into `lastAudibleAt` and prunes entries
    /// that are unloaded or past the grace period. Runs on the existing 60-second monitor, so
    /// the grace material stays fresh without any new polling: one synchronous probe per
    /// loaded tab per tick.
    internal func sampleAudibleTabs(now: Date = Date()) {
        let previouslyAudible = tabActivity.ids(where: \.wasAudible)
        var currentlyAudible: Set<UUID> = []
        for (tabID, managed) in managedTabs {
            let rawPlaying = WebKitSPI.isPlayingAudio(managed.webView)
            if managed.runtime.isPlayingAudio != rawPlaying {
                managed.runtime.isPlayingAudio = rawPlaying
            }
            if rawPlaying && !mutedTabIDs.contains(tabID) {
                tabActivity[tabID].lastAudibleAt = now
                currentlyAudible.insert(tabID)
            }
        }
        // Behavior log: record audio start/stop as transitions against the previous
        // sample only, so a tab that keeps playing costs no repeated writes.
        for tabID in currentlyAudible.subtracting(previouslyAudible) {
            let tab = tabForLog(tabID)
            logBehavior("audioStarted", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in previouslyAudible.subtracting(currentlyAudible) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("audioStopped", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        tabActivity.assign(\.wasAudible, to: currentlyAudible)
        sampleSleepDisablers()
    }

    /// Samples which tabs currently hold a WebKit sleep disabler (`_hasSleepDisabler`)
    /// and logs acquire/release transitions. Runs inside the existing 60-second
    /// sampling, so no new polling is added. This is the evidence per-app energy data
    /// cannot provide: which tab was keeping the Mac awake, and when.
    internal func sampleSleepDisablers() {
        guard experimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return }
        let previous = tabActivity.ids(where: \.heldSleepDisabler)
        var current: Set<UUID> = []
        for (tabID, managed) in managedTabs where managed.hasSleepDisablerNow() {
            current.insert(tabID)
        }
        for tabID in current.subtracting(previous) {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerAcquired", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in previous.subtracting(current) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerReleased", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        tabActivity.assign(\.heldSleepDisabler, to: current)
    }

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
        let currentID = activeTab?.id
        for (tabID, managed) in managedTabs {
            // すでに Warm-and-Freeze で完全凍結済みのタイルは不要に起こさずそのまま維持する (#162)。
            if warmFrozenTabIDs.contains(tabID), tabID != currentID {
                continue
            }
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
        guard !isBrowserForegroundVisible,
              let tabID = activeTab?.id,
              let managed = managedTabs[tabID],
              !tabActivity[tabID].isSilentlyBackgrounded else { return }
        guard !isAudibleTab(tabID) else { return }
        if powerSettings.pauseMediaInBackgroundTabs {
            managed.setMediaPlaybackSuspended(true)
        }
        managed.setBackgroundPowerState(true, settings: inactiveWindowSettings)
        tabActivity[tabID].isSilentlyBackgrounded = true
    }

    public var backgroundLoadedTabCount: Int {
        let currentID = activeTab?.id
        return loadedTabIDs.filter { $0 != currentID }.count
    }

    public func updatePowerSettings(_ mutate: (inout PowerSettings) -> Void) {
        let previousPauseMedia = powerSettings.pauseMediaInBackgroundTabs
        let previousPrewarmFavorites = powerSettings.prewarmFavoriteTabs
        let previousFreezePrewarmed = powerSettings.freezePrewarmedFavorites
        let previousHoverPrewarm = powerSettings.hoverPrewarmFavorites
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
                                  self.activeTab?.id != tabID, self.backgroundVideoID != tabID else { return }
                            managed.setBackgroundPowerState(true, settings: effective, isAudible: false, allowDeepPageSuspend: false)
                        }
                    }
                }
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

    // MARK: - Favorite Grid Prewarm & Warm-and-Freeze (Arc-style Instant Switch, #162)

    public static let maxAutoPrewarmFavoriteCount = 6
    /// この所要時間（ms）以上の初回コールドロードを記録したタイルを「重いサイト」として優先暖気する (#162)。
    public static let slowTileLoadThresholdMs = 2000
    public static let maxWarmFrozenFavoriteCountAC = 8
    public static let maxWarmFrozenFavoriteCountBattery = 4
    public static let maxWarmFrozenFavoriteCountConstrained = 2

    public var effectiveMaxWarmFrozenFavoriteCount: Int {
        guard powerSettings.adaptiveBatteryPowerSaving else {
            return Self.maxWarmFrozenFavoriteCountAC
        }
        if systemPowerProfile.isConstrainedPower {
            return Self.maxWarmFrozenFavoriteCountConstrained
        }
        if systemPowerProfile.powerSource == .battery {
            return Self.maxWarmFrozenFavoriteCountBattery
        }
        return Self.maxWarmFrozenFavoriteCountAC
    }

    public func isTabWarmFrozen(_ tabID: UUID) -> Bool {
        warmFrozenTabIDs.contains(tabID)
    }

    /// タイル単位の暖気ポリシーを更新する (#162)。
    public func setFavoriteWarmupPolicy(_ policy: FavoriteWarmupPolicy, forTabID tabID: UUID) {
        guard let idx = sharedFavorites.firstIndex(where: { $0.id == tabID }) else { return }
        let stored: FavoriteWarmupPolicy? = (policy == .automatic) ? nil : policy
        guard sharedFavorites[idx].warmupPolicy != stored else { return }
        sharedFavorites[idx].warmupPolicy = stored
        let tabTitle = sharedFavorites[idx].displayTitle
        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "warmupPolicy=\(policy.rawValue)")
        scheduleSave()

        switch policy {
        case .always:
            showToast("「\(tabTitle)」を常に暖気（凍結待機）に設定しました")
            if powerSettings.prewarmFavoriteTabs && !loadedTabIDs.contains(tabID) {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(100))
            }
        case .automatic:
            showToast("「\(tabTitle)」の暖気を自動（遅いサイト優先）に設定しました")
            if powerSettings.prewarmFavoriteTabs && !loadedTabIDs.contains(tabID) {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(250))
            }
        case .off:
            showToast("「\(tabTitle)」のバックグラウンド暖気をオフにしました")
            let wasPrewarming = prewarmingFavoriteTabIDs.remove(tabID) != nil
            if hoveredFavoriteTabID == tabID {
                cancelHoverPrewarm()
            }
            if wasPrewarming || warmFrozenTabIDs.contains(tabID),
               activeTab?.id != tabID, backgroundVideoID != tabID, !isAudibleTab(tabID),
               managedTabs[tabID]?.hasBeenActivatedByUser == false {
                unloadWebView(for: tabID, reason: "warmupPolicyOff")
            }
        }
    }

    /// タイルの初回読み込みにかかった時間を測る。最初の `didFinish` は白紙の中継ページの
    /// こともあるため、スクリプトが揃って画面に中身が出るまでを所要時間にする。
    internal func measureTileContentReady(tabID: UUID) {
        guard sharedFavorites.contains(where: { $0.id == tabID }), let managed = managedTabs[tabID] else { return }
        tabActivity[tabID].loadMeasureTask?.cancel()
        tabActivity[tabID].loadMeasureTask = Task { @MainActor [weak self, weak managed] in
            let deadline = ContinuousClock.now + .seconds(60)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self, let managed, self.managedTabs[tabID] === managed,
                      !WebKitSPI.isSuspendedOrSuspending(managed.webView) else { return }
                if managed.hasSettledInitialLoad, !managed.webView.isLoading,
                   await !managed.hasPendingScriptWork(),
                   await managed.capturePageFingerprint()?.isBlank == false,
                   !Task.isCancelled, let elapsedMs = managed.millisecondsSinceInitialLoadStart {
                    self.recordInitialLoadDuration(tabID: tabID, elapsedMs: elapsedMs)
                    self.logBehavior("tabLoadTiming", tabID: tabID, spaceID: self.spaceID(ofTab: tabID),
                                     detail: "contentReady +\(elapsedMs)ms")
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// 初回コールドロード時間（ms）を指数移動平均で記録し、重い SPA（muse.ai, ChatGPT 等）の優先選出に活かす (#162)。
    internal func recordInitialLoadDuration(tabID: UUID, elapsedMs: Int) {
        guard elapsedMs > 0 else { return }
        let clamped = min(120_000, elapsedMs)
        guard let idx = sharedFavorites.firstIndex(where: { $0.id == tabID }) else { return }
        let updated: Int
        if let prev = sharedFavorites[idx].lastInitialLoadDurationMs, prev > 0 {
            updated = (prev * 2 + clamped) / 3
        } else {
            updated = clamped
        }
        if sharedFavorites[idx].lastInitialLoadDurationMs != updated {
            sharedFavorites[idx].lastInitialLoadDurationMs = updated
            scheduleSave()
        }
    }

    /// 優先度付きで自動暖気候補タイルを選出する (#162):
    /// 1. ユーザー明示の `.always` タイル（グリッド順）
    /// 2. 過去の初回ロードが `slowTileLoadThresholdMs` (2000ms) 以上の `.automatic` タイル（遅い順）
    /// 3. その他の `.automatic` タイル（グリッド順）
    /// `.off` 指定のタイルは常に除外する。
    public func plannedFavoritePrewarmCandidates(
        maxCount: Int,
        allowAlwaysOverflowOnBattery: Bool = false
    ) -> [BrowserTab] {
        guard maxCount > 0 else { return [] }
        let activeID = activeTab?.id
        let eligible = sharedFavorites.enumerated().filter { _, tab in
            tab.url != nil
                && !loadedTabIDs.contains(tab.id)
                && tab.id != activeID
                && tab.resolvedWarmupPolicy != .off
        }
        guard !eligible.isEmpty else { return [] }

        let alwaysItems = eligible.filter { $0.element.resolvedWarmupPolicy == .always }
        let autoItems = eligible.filter { $0.element.resolvedWarmupPolicy == .automatic }
        let slowAuto = autoItems
            .filter { ($0.element.lastInitialLoadDurationMs ?? 0) >= Self.slowTileLoadThresholdMs }
            .sorted { lhs, rhs in
                let lMs = lhs.element.lastInitialLoadDurationMs ?? 0
                let rMs = rhs.element.lastInitialLoadDurationMs ?? 0
                if lMs != rMs { return lMs > rMs }
                return lhs.offset < rhs.offset
            }
        let regularAuto = autoItems.filter { ($0.element.lastInitialLoadDurationMs ?? 0) < Self.slowTileLoadThresholdMs }

        let ordered = (alwaysItems + slowAuto + regularAuto).map(\.element)
        let effectiveCap: Int
        if allowAlwaysOverflowOnBattery {
            effectiveCap = min(Self.maxAutoPrewarmFavoriteCount, max(maxCount, alwaysItems.count))
        } else {
            effectiveCap = maxCount
        }
        return Array(ordered.prefix(effectiveCap))
    }

    internal func cancelFavoritePrewarm() {
        favoritePrewarmTask?.cancel()
        favoritePrewarmTask = nil
        // ホバー暖気と集合を共有するため、各タスクの終了時に自身の ID だけを外す。
    }

    internal func cancelHoverPrewarm() {
        hoverPrewarmTask?.cancel()
        hoverPrewarmTask = nil
        hoveredFavoriteTabID = nil
    }

    internal func scheduleFavoritePrewarmIfNeeded(initialDelay: Duration = .milliseconds(350)) {
        guard allowsAutomaticFavoritePrewarm,
              powerSettings.prewarmFavoriteTabs,
              !stoppedTabsForWindowClose else {
            return
        }
        guard effectiveMaxAutoPrewarmFavoriteCount > 0 || prewarmsOnlyExplicitTiles else {
            logBehavior("powerDecision", detail: "prewarmSkipped reason=powerConstrained")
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

    /// 起動直後など前面タブが初回読み込み中の場合、リソース競合を避けるため短時間だけ先行を譲る (#162)。
    private func waitForActiveTabInitialLoadBriefly(maxWait: Duration = .milliseconds(2500)) async {
        guard let activeID = activeTab?.id,
              let activeManaged = managedTabs[activeID],
              !activeManaged.hasSettledInitialLoad else {
            return
        }
        let deadline = ContinuousClock.now + maxWait
        while !Task.isCancelled
            && activeTab?.id == activeID
            && managedTabs[activeID]?.hasSettledInitialLoad == false
            && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// 単一タイルの暖気ロードと SPA ハイドレーション待機を完走させ、未選択のままなら凍結待機へ移行する (#162)。
    private func awaitPrewarmSettlementAndPark(
        tabID: UUID,
        managed: ManagedWebTab,
        spaceID: UUID,
        perTabTimeout: Duration,
        hydrationSettleDelay: Duration
    ) async {
        let deadline = ContinuousClock.now + perTabTimeout

        let started = ContinuousClock.now

        // クロスホスト認証リダイレクト (#130) で `hasSettledInitialLoad` が再リセットされた場合も含め、
        // 最終ページの初回ロード完了＋SPA ハイドレーション安定化まで背面フルサイズ・非スロットルで待機する。
        while !Task.isCancelled
            && activeTab?.id != tabID
            && managedTabs[tabID] === managed && prewarmingFavoriteTabIDs.contains(tabID)
            && ContinuousClock.now < deadline {
            if !managed.hasSettledInitialLoad {
                try? await Task.sleep(for: .milliseconds(80))
                continue
            }
            if hydrationSettleDelay > .zero {
                let settleDeadline = min(deadline, ContinuousClock.now + hydrationSettleDelay)
                var redirectedDuringSettle = false
                while !Task.isCancelled
                    && activeTab?.id != tabID
                    && managedTabs[tabID] === managed && prewarmingFavoriteTabIDs.contains(tabID)
                    && ContinuousClock.now < settleDeadline {
                    if !managed.hasSettledInitialLoad {
                        redirectedDuringSettle = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                }
                if redirectedDuringSettle {
                    continue
                }
            }
            // スクリプトの再試行が収まったら、描画の猶予をもう一度取る (#184)。
            if await managed.hasPendingScriptWork() {
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            // 画面が白いままの中継ページは、読み込み完了と数えない。
            if hydrationSettleDelay > .zero, await managed.capturePageFingerprint()?.isBlank == true {
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            break
        }

        guard managedTabs[tabID] === managed else { return }
        // ホバーが外れた場合などの打ち切りは、時間切れと区別して記録する。
        let cancelled = Task.isCancelled || !prewarmingFavoriteTabIDs.contains(tabID)
        prewarmingFavoriteTabIDs.remove(tabID)

        let elapsed = (ContinuousClock.now - started).components
        let elapsedMs = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        let outcome = activeTab?.id == tabID || managed.hasBeenActivatedByUser
            ? "prewarmSelected"
            : cancelled ? "prewarmCancelled"
            : (ContinuousClock.now < deadline && managed.hasSettledInitialLoad ? "prewarmLoaded" : "prewarmIncomplete")
        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID, detail: "\(outcome) ms=\(elapsedMs)")

        if activeTab?.id != tabID, !managed.hasBeenActivatedByUser {
            if Task.isCancelled {
                await parkPrewarmedFavoriteTab(tabID: tabID, spaceID: spaceID, allowFreeze: false)
            } else {
                startFavoriteSettle(tabID: tabID, spaceID: spaceID)
            }
        }
    }

    /// 凍結前の確認は時間がかかるため、次のタイルの暖気を待たせずに別のタスクで進める。
    internal func startFavoriteSettle(tabID: UUID, spaceID: UUID) {
        tabActivity[tabID].favoriteSettleTask?.cancel()
        // 待つ間もウィンドウに載せたままにして、描画と読み込みを止めない。
        prewarmingFavoriteTabIDs.insert(tabID)
        tabActivity[tabID].favoriteSettleTask = Task { @MainActor [weak self] in
            await self?.parkPrewarmedFavoriteTab(tabID: tabID, spaceID: spaceID)
            guard let self, !Task.isCancelled else { return }
            self.prewarmingFavoriteTabIDs.remove(tabID)
            self.tabActivity[tabID].favoriteSettleTask = nil
        }
    }

    /// 凍結してよい状態になるまで待つ。戻り値は見送る理由で、nil なら凍結できる。
    /// 読み込みとスクリプトが終わり、画面が白紙でないまま変化せず、通信も止まっていることを条件にする。
    private func waitForFavoriteToSettle(tabID: UUID, managed: ManagedWebTab) async -> String? {
        managed.startNetworkActivityTracking()
        let deadline = ContinuousClock.now + favoriteSettleTimeout
        var reference: PageFingerprint?
        var stableSince = ContinuousClock.now
        while true {
            guard !Task.isCancelled else { return "cancelled" }
            if activeTab?.id == tabID || managed.hasBeenActivatedByUser { return "selected" }
            guard managedTabs[tabID] === managed, canFreezeFavorite(tabID) else { return "notEligible" }

            let waiting: String?
            if !managed.hasSettledInitialLoad || managed.webView.isLoading {
                waiting = "stillLoading"
                reference = nil
            } else if await managed.hasPendingScriptWork() {
                waiting = "scriptsBusy"
                reference = nil
            } else if let screen = await managed.capturePageFingerprint() {
                if screen.isBlank {
                    waiting = "blankScreen"
                    reference = nil
                } else {
                    if reference.map(screen.differs) ?? true {
                        reference = screen
                        stableSince = .now
                    }
                    if ContinuousClock.now - stableSince < favoriteScreenStableDuration {
                        waiting = "screenChanging"
                    } else if !managed.isNetworkQuiet(for: favoriteNetworkQuietDuration) {
                        waiting = "networkBusy"
                    } else {
                        waiting = nil
                    }
                }
            } else {
                waiting = "noSnapshot"
                reference = nil
            }

            guard let waiting else { return nil }
            guard ContinuousClock.now < deadline else {
                tabActivity[tabID].favoriteSettleFailedAt = Date()
                return waiting
            }
            try? await Task.sleep(for: favoriteSettlePollInterval)
        }
    }

    private func canFreezeFavorite(_ id: UUID) -> Bool {
        powerSettings.freezePrewarmedFavorites && effectiveExperimentalSettings.masterSPIEnabled
            && activeTab?.id != id && backgroundVideoID != id
            && sharedFavorites.contains { $0.id == id && $0.resolvedWarmupPolicy != .off }
    }

    // WebKit の完了を待つ間に選択や設定が変わった場合は休止を取り消す。
    private func acceptFavoriteFreeze(_ id: UUID, managed: ManagedWebTab) -> Bool {
        guard managedTabs[id] === managed else { return false }
        guard canFreezeFavorite(id), !Task.isCancelled else {
            WebKitSPI.ensureResumed(managed.webView) {}
            return false
        }
        return true
    }

    /// 総スイッチや SPI のセーフモードで凍結が使えない場合は false (#184)。
    public var isFavoriteFreezeAvailable: Bool {
        effectiveExperimentalSettings.masterSPIEnabled && !WebKitSPI.isSafeModeActive
    }

    private func freezeSkipReason(tabID: UUID, managed: ManagedWebTab, allowFreeze: Bool) -> String? {
        if !isFavoriteFreezeAvailable { return "spiUnavailable" }
        if !powerSettings.freezePrewarmedFavorites { return "freezeDisabled" }
        if !allowFreeze { return "cancelled" }
        if !canFreezeFavorite(tabID) { return "notEligible" }
        if isAudibleTab(tabID) { return "audible" }
        return nil
    }

    /// 暖気完了後の未選択タイルを Warm-and-Freeze（`_suspendPage:` 凍結待機）または通常の背景省電力状態へ移行する (#162)。
    internal func parkPrewarmedFavoriteTab(tabID: UUID, spaceID: UUID, allowFreeze: Bool = true) async {
        guard activeTab?.id != tabID,
              tabID != backgroundVideoID,
              let managed = managedTabs[tabID] else {
            return
        }
        tabActivity[tabID].isSilentlyBackgrounded = true

        let effective = effectiveExperimentalSettings
        let started = ContinuousClock.now
        var skipReason = freezeSkipReason(tabID: tabID, managed: managed, allowFreeze: allowFreeze)
        if skipReason == nil {
            skipReason = await waitForFavoriteToSettle(tabID: tabID, managed: managed)
            // 待つ間に開かれたタイルは、選択側の処理に任せる。
            if skipReason == "selected" { return }
        }
        // 確認を待つ間に選択や設定が変わっていないかを見直す。
        guard activeTab?.id != tabID, backgroundVideoID != tabID, managedTabs[tabID] === managed else { return }
        if skipReason == nil {
            skipReason = freezeSkipReason(tabID: tabID, managed: managed, allowFreeze: allowFreeze)
        }
        if skipReason == nil {
            let frozen = await managed.freezeForWarmStandby(settings: effective)
            if frozen {
                guard acceptFavoriteFreeze(tabID, managed: managed) else { return }
                warmFrozenTabIDs.insert(tabID)
                tabActivity[tabID].favoriteSettleFailedAt = nil
                let waited = (ContinuousClock.now - started).components
                logBehavior("powerDecision", tabID: tabID, spaceID: spaceID,
                            detail: "prewarmFrozen settleMs=\(waited.seconds * 1000 + waited.attoseconds / 1_000_000_000_000_000)")
                evictExcessWarmFrozenFavoritesIfNeeded(protecting: tabID)
                return
            }
            guard activeTab?.id != tabID, backgroundVideoID != tabID,
                  managedTabs[tabID] === managed else { return }
            skipReason = "freezeFailed"
        }
        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID, detail: "prewarmParked reason=\(skipReason ?? "unknown")")

        var prewarmParkSettings = effective
        prewarmParkSettings.enableBackgroundAnimationFreeze = false
        managed.setBackgroundPowerState(
            true,
            settings: prewarmParkSettings,
            isAudible: false,
            allowDeepPageSuspend: false
        )
    }

    /// Prewarms unloaded tabs in the cross-Space shared Favorites grid, a few at a time, behind
    /// the visible canvas so clicking any grid tile from any Space opens instantaneously.
    /// Background media is muted during prewarm so sites like YouTube never play audio until selected.
    @discardableResult
    public func prewarmFavoriteTabs(
        inSpaceID spaceID: UUID? = nil,
        maxCount: Int? = nil,
        perTabTimeout: Duration = .seconds(15),
        interTabCooldown: Duration = .milliseconds(250),
        postFinishHydrationDelay: Duration? = nil,
        requireOpenWindow: Bool = false
    ) async -> Int {
        let explicitOnly = requireOpenWindow && prewarmsOnlyExplicitTiles
        let defaultCap = requireOpenWindow && !explicitOnly
            ? effectiveMaxAutoPrewarmFavoriteCount
            : Self.maxAutoPrewarmFavoriteCount
        let resolvedMaxCount = maxCount ?? defaultCap
        guard powerSettings.prewarmFavoriteTabs, !stoppedTabsForWindowClose, resolvedMaxCount > 0 else { return 0 }
        if requireOpenWindow && openMainWindowCount == 0 {
            return 0
        }
        let resolvedSpaceID = spaceID ?? activeSpaceID
        guard let space = spaces.first(where: { $0.id == resolvedSpaceID && !$0.isArchived }) else {
            return 0
        }

        if requireOpenWindow {
            await waitForActiveTabInitialLoadBriefly()
            guard !Task.isCancelled, !stoppedTabsForWindowClose, openMainWindowCount > 0 else { return 0 }
        }

        let allowBatteryAlwaysOverflow = requireOpenWindow
            && maxCount == nil
            && powerSettings.adaptiveBatteryPowerSaving
            && systemPowerProfile.powerSource == .battery
            && !systemPowerProfile.isConstrainedPower
        let candidates = plannedFavoritePrewarmCandidates(
            maxCount: resolvedMaxCount,
            allowAlwaysOverflowOnBattery: allowBatteryAlwaysOverflow
        ).filter { !explicitOnly || $0.resolvedWarmupPolicy == .always }

        let effectiveHydrationDelay: Duration
        if let explicit = postFinishHydrationDelay {
            effectiveHydrationDelay = explicit
        } else if perTabTimeout < .seconds(1) {
            effectiveHydrationDelay = .zero
        } else {
            effectiveHydrationDelay = postFinishHydrationSettleDelay
        }

        if requireOpenWindow {
            logBehavior("powerDecision", spaceID: resolvedSpaceID,
                        detail: "prewarmBatch candidates=\(candidates.count) explicitOnly=\(explicitOnly)")
        }

        var prewarmedCount = 0
        // 読み込みは数枚ずつ進め、1 枚が終わるたびに次を始める。取り消しは各タスクにも伝わる。
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            for tab in candidates {
                if running >= favoritePrewarmConcurrency {
                    await group.next()
                    running -= 1
                }
                guard !Task.isCancelled,
                      powerSettings.prewarmFavoriteTabs,
                      !stoppedTabsForWindowClose else {
                    break
                }
                if requireOpenWindow && effectiveMaxAutoPrewarmFavoriteCount == 0
                    && !(prewarmsOnlyExplicitTiles && tab.resolvedWarmupPolicy == .always) {
                    break
                }
                if requireOpenWindow, prewarmedCount >= effectiveMaxAutoPrewarmFavoriteCount,
                   tab.resolvedWarmupPolicy != .always { break }
                guard activeTab?.id != tab.id, !loadedTabIDs.contains(tab.id),
                      let liveTab = sharedFavorites.first(where: { $0.id == tab.id }),
                      liveTab.resolvedWarmupPolicy != .off else {
                    continue
                }

                prewarmingFavoriteTabIDs.insert(liveTab.id)
                let managed = ensureManagedTab(for: liveTab, in: space)
                // Keep prewarming tabs silent until the user explicitly switches to them.
                if activeTab?.id != liveTab.id {
                    managed.setMediaPlaybackSuspended(true)
                }
                prewarmedCount += 1
                logBehavior("powerDecision", tabID: liveTab.id, spaceID: resolvedSpaceID, detail: "prewarmStarted")

                let startedID = liveTab.id
                group.addTask { [weak self] in
                    await self?.awaitPrewarmSettlementAndPark(
                        tabID: startedID,
                        managed: managed,
                        spaceID: resolvedSpaceID,
                        perTabTimeout: perTabTimeout,
                        hydrationSettleDelay: effectiveHydrationDelay
                    )
                }
                running += 1

                if interTabCooldown > .zero {
                    try? await Task.sleep(for: interTabCooldown)
                }
            }
        }
        return prewarmedCount
    }

    // MARK: - Hover Speculation Prewarm (#162)

    /// タイルへのカーソルホバーに応じて未読み込みタブを先読みする (#162)。
    /// 一瞬横切るだけの誤爆を防ぐため `hoverPrewarmDelay`（既定 100ms）連続滞在後に開始する。
    public func handleFavoriteTileHoverChanged(tabID: UUID, isHovered: Bool) {
        if !isHovered {
            if hoveredFavoriteTabID == tabID {
                cancelHoverPrewarm()
            }
            return
        }

        guard powerSettings.hoverPrewarmFavorites,
              !stoppedTabsForWindowClose,
              !systemPowerProfile.isUnderThermalPressure,
              activeTab?.id != tabID,
              !loadedTabIDs.contains(tabID),
              let tab = sharedFavorites.first(where: { $0.id == tabID }),
              tab.url != nil,
              tab.resolvedWarmupPolicy != .off else {
            return
        }

        hoveredFavoriteTabID = tabID
        hoverPrewarmTask?.cancel()
        let delay = hoverPrewarmDelay
        hoverPrewarmTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, self.hoveredFavoriteTabID == tabID else { return }
            await self.hoverPrewarmFavoriteTab(tabID)
        }
    }

    @discardableResult
    public func hoverPrewarmFavoriteTab(
        _ tabID: UUID,
        perTabTimeout: Duration = .seconds(12),
        postFinishHydrationDelay: Duration? = nil
    ) async -> Bool {
        guard powerSettings.hoverPrewarmFavorites,
              !stoppedTabsForWindowClose,
              !systemPowerProfile.isUnderThermalPressure,
              activeTab?.id != tabID,
              !loadedTabIDs.contains(tabID),
              let liveTab = sharedFavorites.first(where: { $0.id == tabID }),
              liveTab.url != nil,
              liveTab.resolvedWarmupPolicy != .off else {
            return false
        }

        let space = activeSpace
        prewarmingFavoriteTabIDs.insert(liveTab.id)
        let managed = ensureManagedTab(for: liveTab, in: space)
        if activeTab?.id != liveTab.id {
            managed.setMediaPlaybackSuspended(true)
        }
        logBehavior("powerDecision", tabID: liveTab.id, spaceID: space.id, detail: "hoverPrewarmStarted")

        let hydrationDelay = postFinishHydrationDelay ?? (perTabTimeout < .seconds(1) ? .zero : postFinishHydrationSettleDelay)
        await awaitPrewarmSettlementAndPark(
            tabID: liveTab.id,
            managed: managed,
            spaceID: space.id,
            perTabTimeout: perTabTimeout,
            hydrationSettleDelay: hydrationDelay
        )
        return true
    }

    // MARK: - Idle Favorite Re-Freeze & Memory Pressure Guard (#162)

    /// 使用後にバックグラウンドへ回ったタイルが一定時間アイドルになったら、再び凍結待機へ戻す (#162)。
    /// 音声再生中や AI ストリーミング生成中は安全に除外する。
    @discardableResult
    public func refreezeIdleFavoriteTabsIfNeeded(now: Date = Date()) async -> Int {
        let effective = effectiveExperimentalSettings
        guard powerSettings.freezePrewarmedFavorites,
              effective.masterSPIEnabled,
              !WebKitSPI.isSafeModeActive else {
            return 0
        }
        let currentID = activeTab?.id
        var frozenCount = 0

        for tab in sharedFavorites {
            let tabID = tab.id
            guard tabID != currentID,
                  tab.resolvedWarmupPolicy != .off,
                  tabID != backgroundVideoID,
                  !prewarmingFavoriteTabIDs.contains(tabID),
                  !warmFrozenTabIDs.contains(tabID),
                  let managed = managedTabs[tabID],
                  managed.hasSettledInitialLoad,
                  !managed.webView.isLoading,
                  !WebKitSPI.isSuspendedOrSuspending(managed.webView),
                  now.timeIntervalSince(tab.lastAccessedAt) >= favoriteRefreezeIdleInterval else {
                continue
            }
            // 一度も開いていないタイルは、暖気直後と同じ確認をしてから凍結する。
            // 収まらなかったページを撮り続けないよう、次の確認は 10 分空ける。
            if !managed.hasBeenActivatedByUser {
                if tabActivity[tabID].favoriteSettleFailedAt.map({ now.timeIntervalSince($0) >= 600 }) ?? true {
                    startFavoriteSettle(tabID: tabID, spaceID: spaceID(ofTab: tabID) ?? activeSpaceID)
                }
                continue
            }
            if !managed.isNetworkQuiet(for: favoriteNetworkQuietDuration) { continue }
            if await isAudibleTabAsync(tabID, now: now) { continue }
            if await managed.hasPendingScriptWork() { continue }
            if await managed.isLikelyGeneratingInteractiveResponse() { continue }
            guard !Task.isCancelled,
                  canFreezeFavorite(tabID),
                  self.tab(withID: tabID)?.lastAccessedAt == tab.lastAccessedAt,
                  managedTabs[tabID] === managed else {
                continue
            }
            if await managed.freezeForWarmStandby(settings: effective),
               acceptFavoriteFreeze(tabID, managed: managed) {
                warmFrozenTabIDs.insert(tabID)
                tabActivity[tabID].isSilentlyBackgrounded = true
                logBehavior("powerDecision", tabID: tabID, spaceID: spaceID(ofTab: tabID), detail: "favoriteRefrozen")
                frozenCount += 1
            }
        }
        if frozenCount > 0 {
            evictExcessWarmFrozenFavoritesIfNeeded()
        }
        return frozenCount
    }

    /// 凍結待機タイル数が電源状態ごとの上限を超えた場合、最も古い非 `.always` タイルから LRU で解放する (#162)。
    @discardableResult
    internal func evictExcessWarmFrozenFavoritesIfNeeded(protecting protectedTabID: UUID? = nil) -> Int {
        let cap = effectiveMaxWarmFrozenFavoriteCount
        guard warmFrozenTabIDs.count > cap else { return 0 }
        let currentID = activeTab?.id

        let candidates = sharedFavorites
            .filter { tab in
                warmFrozenTabIDs.contains(tab.id)
                    && tab.id != currentID
                    && tab.id != protectedTabID
                    && tab.id != backgroundVideoID
                    && tab.resolvedWarmupPolicy != .always
            }
            .sorted { $0.lastAccessedAt < $1.lastAccessedAt }

        var evicted = 0
        for victim in candidates where warmFrozenTabIDs.count > cap {
            unloadWebView(for: victim.id, reason: "warmFrozenCapEvicted")
            evicted += 1
        }
        return evicted
    }

    /// macOS カーネルのメモリ圧迫通知に応じて、凍結待機中の裏タイルを LRU 順で安全に解放する (#162)。
    /// `warning`: 非 `.always` を優先して凍結タイルの半数（最低 1 件）を解放。
    /// `critical`: アクティブ・音声再生中を除く全凍結タイルを解放。
    @discardableResult
    public func handleMemoryPressure(level: SystemMemoryPressureLevel) -> Int {
        history.releaseCaches()
        let currentID = activeTab?.id
        let frozenTabs = sharedFavorites
            .filter { tab in
                warmFrozenTabIDs.contains(tab.id)
                    && tab.id != currentID
                    && tab.id != backgroundVideoID
                    && !isAudibleTab(tab.id)
            }
            .sorted { lhs, rhs in
                let lAlways = lhs.resolvedWarmupPolicy == .always
                let rAlways = rhs.resolvedWarmupPolicy == .always
                if lAlways != rAlways { return !lAlways }
                return lhs.lastAccessedAt < rhs.lastAccessedAt
            }

        guard !frozenTabs.isEmpty else { return 0 }

        let targetCount: Int
        switch level {
        case .warning:
            targetCount = max(1, (frozenTabs.count + 1) / 2)
        case .critical:
            targetCount = frozenTabs.count
        }

        var evicted = 0
        for victim in frozenTabs.prefix(targetCount) {
            if level == .warning && victim.resolvedWarmupPolicy == .always && evicted > 0 {
                break
            }
            unloadWebView(for: victim.id, reason: "memoryPressure_\(level.rawValue)")
            evicted += 1
        }
        if evicted > 0 {
            logBehavior("powerDecision", detail: "memoryPressureEvicted count=\(evicted) level=\(level.rawValue)")
        }
        return evicted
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
