import Foundation
import Observation
@preconcurrency import WebKit

/// タイルの暖気がブラウザ本体に頼むこと。
@MainActor
internal protocol FavoriteWarmupHost: ToastPresenting {
    var spaces: [Space] { get }
    var activeSpace: Space { get }
    var activeSpaceID: UUID { get }
    var activeTab: BrowserTab? { get }
    var visibleTabIDs: Set<UUID> { get }
    var sharedFavorites: [BrowserTab] { get set }
    var managedTabs: [UUID: ManagedWebTab] { get }
    var loadedTabIDs: Set<UUID> { get }
    var tabActivity: TabActivityTable { get set }
    var video: BackgroundVideo { get }
    var powerSettings: PowerSettings { get }
    var systemPowerProfile: SystemPowerProfile { get }
    var effectiveExperimentalSettings: ExperimentalEngineSettings { get }
    var openMainWindowCount: Int { get }
    var stoppedTabsForWindowClose: Bool { get }
    /// テストでは自動の暖気を始めない。
    var allowsAutomaticFavoritePrewarm: Bool { get }
    func tab(withID tabID: UUID) -> BrowserTab?
    func spaceID(ofTab tabID: UUID) -> UUID?
    func isTabVisible(_ id: UUID) -> Bool
    func isAudibleTab(_ tabID: UUID, now: Date) -> Bool
    func isAudibleTabAsync(_ tabID: UUID, now: Date) async -> Bool
    func ensureManagedTab(for tab: BrowserTab, in space: Space) -> ManagedWebTab
    func unloadWebView(for tabID: UUID, reason: String)
    func scheduleSave()
    func logBehavior(_ kind: String, tabID: UUID?, spaceID: UUID?, url: String?, title: String?, detail: String?)
}

extension BrowserStore: FavoriteWarmupHost {}

/// グリッドのタイルを先に読み込み、凍結して待たせる (#162)。対象の選出、完了の見極め、解放を受け持つ。
@MainActor
@Observable
public final class FavoriteWarmup {
    /// 見えない位置で読み込み中のタイル。
    public internal(set) var prewarmingTabIDs: Set<UUID> = []
    /// 読み込みを終え、凍結して待っているタイル。
    public internal(set) var frozenTabIDs: Set<UUID> = []

    @ObservationIgnored internal weak var host: (any FavoriteWarmupHost)?
    @ObservationIgnored internal var prewarmTask: Task<Void, Never>?
    @ObservationIgnored internal var hoverTask: Task<Void, Never>?
    @ObservationIgnored internal var hoveredTabID: UUID?

    /// ホバーから先読みを始めるまでの時間。横切っただけでは始めない。
    @ObservationIgnored internal var hoverDelay: Duration = .milliseconds(100)
    /// 読み込み完了後に、ページのスクリプトが画面を組み立てるのを待つ時間。
    @ObservationIgnored internal var defaultHydrationDelay: Duration = .seconds(3)
    /// 凍結前に画面と通信が収まるのを待つ上限・確認の間隔・静かだとみなす時間。
    @ObservationIgnored internal var settleTimeout: Duration = .seconds(60)
    @ObservationIgnored internal var settlePollInterval: Duration = .seconds(1)
    @ObservationIgnored internal var networkQuietDuration: Duration = .milliseconds(1500)
    @ObservationIgnored internal var screenStableDuration: Duration = .seconds(2)
    /// 使ったタイルを、隠してから凍結し直すまでの時間。
    @ObservationIgnored internal var refreezeIdleInterval: TimeInterval = 2 * 60

    /// 選択・移動・終了したタイルを暖気の対象から外す。
    internal func release(_ tabID: UUID) {
        prewarmingTabIDs.remove(tabID)
        frozenTabIDs.remove(tabID)
        if hoveredTabID == tabID { cancelHoverPrewarm() }
    }

    internal func logBehavior(_ kind: String, tabID: UUID? = nil, spaceID: UUID? = nil, detail: String) {
        host?.logBehavior(kind, tabID: tabID, spaceID: spaceID, url: nil, title: nil, detail: detail)
    }

    internal func isAudibleTab(_ tabID: UUID) -> Bool {
        host?.isAudibleTab(tabID, now: Date()) ?? false
    }

    /// 低電力モードでは自動の暖気を止め、「常に暖気」のタイルとホバー時だけを暖気する (#173)。
    /// 本体が高温のときはそれらも止め、適応型省電力がオフなら制限しない。
    public var prewarmsOnlyExplicitTiles: Bool {
        guard let host else { return false }
        return host.powerSettings.adaptiveBatteryPowerSaving
            && host.systemPowerProfile.isLowPowerMode
            && !host.systemPowerProfile.isUnderThermalPressure
    }

    /// 事前読み込みがオンなのに、起動時の暖気の対象が 1 件もない理由。対象がある場合は nil。
    public var startupPrewarmBlocker: StartupPrewarmBlocker? {
        guard let host else { return nil }
        guard host.powerSettings.prewarmFavoriteTabs, !host.sharedFavorites.isEmpty else { return nil }
        if host.sharedFavorites.allSatisfy({ $0.resolvedWarmupPolicy == .off }) { return .allTilesOff }
        if prewarmsOnlyExplicitTiles {
            return host.sharedFavorites.contains { $0.resolvedWarmupPolicy == .always } ? nil : .lowPowerWithoutAlwaysTile
        }
        return effectiveMaxAutoPrewarmFavoriteCount == 0 ? .thermalPressure : nil
    }

    /// 同時に読み込む暖気タイルの数。バッテリー駆動・低電力・高温のときは控える。
    public var favoritePrewarmConcurrency: Int {
        guard let host else { return 0 }
        guard host.powerSettings.adaptiveBatteryPowerSaving else { return 3 }
        return host.systemPowerProfile.powerSource == .battery || host.systemPowerProfile.isConstrainedPower ? 2 : 3
    }

    public var effectiveMaxAutoPrewarmFavoriteCount: Int {
        guard let host else { return 0 }
        guard host.powerSettings.adaptiveBatteryPowerSaving else {
            return Self.maxAutoPrewarmFavoriteCount
        }
        return host.systemPowerProfile.effectiveMaxAutoPrewarmFavoriteCount(base: Self.maxAutoPrewarmFavoriteCount)
    }

    public static let maxAutoPrewarmFavoriteCount = 6
    /// この所要時間（ms）以上の初回コールドロードを記録したタイルを「重いサイト」として優先暖気する (#162)。
    public static let slowTileLoadThresholdMs = 2000
    public static let maxWarmFrozenFavoriteCountAC = 8
    public static let maxWarmFrozenFavoriteCountBattery = 4
    public static let maxWarmFrozenFavoriteCountConstrained = 2

    public var effectiveMaxWarmFrozenFavoriteCount: Int {
        guard let host else { return 0 }
        guard host.powerSettings.adaptiveBatteryPowerSaving else {
            return Self.maxWarmFrozenFavoriteCountAC
        }
        if host.systemPowerProfile.isConstrainedPower {
            return Self.maxWarmFrozenFavoriteCountConstrained
        }
        if host.systemPowerProfile.powerSource == .battery {
            return Self.maxWarmFrozenFavoriteCountBattery
        }
        return Self.maxWarmFrozenFavoriteCountAC
    }

    public func isTabWarmFrozen(_ tabID: UUID) -> Bool {
        frozenTabIDs.contains(tabID)
    }

    /// タイル単位の暖気ポリシーを更新する (#162)。
    public func setFavoriteWarmupPolicy(_ policy: FavoriteWarmupPolicy, forTabID tabID: UUID) {
        guard let host else { return }
        guard let idx = host.sharedFavorites.firstIndex(where: { $0.id == tabID }) else { return }
        let stored: FavoriteWarmupPolicy? = (policy == .automatic) ? nil : policy
        guard host.sharedFavorites[idx].warmupPolicy != stored else { return }
        host.sharedFavorites[idx].warmupPolicy = stored
        let tabTitle = host.sharedFavorites[idx].displayTitle
        logBehavior("powerDecision", tabID: tabID, spaceID: host.spaceID(ofTab: tabID), detail: "warmupPolicy=\(policy.rawValue)")
        host.scheduleSave()

        switch policy {
        case .always:
            host.presentToast(L10n.tr("「\(tabTitle)」を常に暖気（凍結待機）に設定しました"))
            if host.powerSettings.prewarmFavoriteTabs && !host.loadedTabIDs.contains(tabID) {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(100))
            }
        case .automatic:
            host.presentToast(L10n.tr("「\(tabTitle)」の暖気を自動（遅いサイト優先）に設定しました"))
            if host.powerSettings.prewarmFavoriteTabs && !host.loadedTabIDs.contains(tabID) {
                scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(250))
            }
        case .off:
            host.presentToast(L10n.tr("「\(tabTitle)」のバックグラウンド暖気をオフにしました"))
            let wasPrewarming = prewarmingTabIDs.remove(tabID) != nil
            if hoveredTabID == tabID {
                cancelHoverPrewarm()
            }
            if wasPrewarming || frozenTabIDs.contains(tabID),
               !host.isTabVisible(tabID), host.video.tabID != tabID, !isAudibleTab(tabID),
               host.managedTabs[tabID]?.hasBeenActivatedByUser == false {
                host.unloadWebView(for: tabID, reason: "warmupPolicyOff")
            }
        }
    }

    /// タイルの初回読み込みにかかった時間を測る。最初の `didFinish` は白紙の中継ページの
    /// こともあるため、スクリプトが揃って画面に中身が出るまでを所要時間にする。
    internal func measureTileContentReady(tabID: UUID) {
        guard let host else { return }
        guard host.sharedFavorites.contains(where: { $0.id == tabID }), let managed = host.managedTabs[tabID] else { return }
        host.tabActivity[tabID].loadMeasureTask?.cancel()
        host.tabActivity[tabID].loadMeasureTask = Task { @MainActor [weak self, weak managed] in
            let deadline = ContinuousClock.now + .seconds(60)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self, let host = self.host, let managed, host.managedTabs[tabID] === managed,
                      !WebKitSPI.isSuspendedOrSuspending(managed.webView) else { return }
                if managed.hasSettledInitialLoad, !managed.webView.isLoading,
                   await !managed.hasPendingScriptWork(),
                   await managed.capturePageFingerprint()?.isBlank == false,
                   !Task.isCancelled, let elapsedMs = managed.millisecondsSinceInitialLoadStart {
                    recordInitialLoadDuration(tabID: tabID, elapsedMs: elapsedMs)
                    logBehavior("tabLoadTiming", tabID: tabID, spaceID: host.spaceID(ofTab: tabID),
                                     detail: "contentReady +\(elapsedMs)ms")
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// 初回コールドロード時間（ms）を指数移動平均で記録し、重い SPA（muse.ai, ChatGPT 等）の優先選出に活かす (#162)。
    internal func recordInitialLoadDuration(tabID: UUID, elapsedMs: Int) {
        guard let host else { return }
        guard elapsedMs > 0 else { return }
        let clamped = min(120_000, elapsedMs)
        guard let idx = host.sharedFavorites.firstIndex(where: { $0.id == tabID }) else { return }
        let updated: Int
        if let prev = host.sharedFavorites[idx].lastInitialLoadDurationMs, prev > 0 {
            updated = (prev * 2 + clamped) / 3
        } else {
            updated = clamped
        }
        if host.sharedFavorites[idx].lastInitialLoadDurationMs != updated {
            host.sharedFavorites[idx].lastInitialLoadDurationMs = updated
            host.scheduleSave()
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
        guard let host else { return [] }
        guard maxCount > 0 else { return [] }
        let activeID = host.activeTab?.id
        let eligible = host.sharedFavorites.enumerated().filter { _, tab in
            tab.url != nil
                && !host.loadedTabIDs.contains(tab.id)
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
        prewarmTask?.cancel()
        prewarmTask = nil
        // ホバー暖気と集合を共有するため、各タスクの終了時に自身の ID だけを外す。
    }

    internal func cancelHoverPrewarm() {
        hoverTask?.cancel()
        hoverTask = nil
        hoveredTabID = nil
    }

    internal func scheduleFavoritePrewarmIfNeeded(initialDelay: Duration = .milliseconds(350)) {
        guard let host else { return }
        guard host.allowsAutomaticFavoritePrewarm,
              host.powerSettings.prewarmFavoriteTabs,
              !host.stoppedTabsForWindowClose else {
            return
        }
        guard effectiveMaxAutoPrewarmFavoriteCount > 0 || prewarmsOnlyExplicitTiles else {
            logBehavior("powerDecision", detail: "prewarmSkipped reason=powerConstrained")
            return
        }
        let targetSpaceID = host.activeSpaceID
        prewarmTask?.cancel()
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: initialDelay)
            guard !Task.isCancelled, let self else { return }
            await self.prewarmFavoriteTabs(inSpaceID: targetSpaceID, requireOpenWindow: true)
        }
    }

    /// 起動直後など前面タブが初回読み込み中の場合、リソース競合を避けるため短時間だけ先行を譲る (#162)。
    internal func waitForActiveTabInitialLoadBriefly(maxWait: Duration = .milliseconds(2500)) async {
        guard let host else { return }
        guard let activeID = host.activeTab?.id,
              let activeManaged = host.managedTabs[activeID],
              !activeManaged.hasSettledInitialLoad else {
            return
        }
        let deadline = ContinuousClock.now + maxWait
        while !Task.isCancelled
            && host.activeTab?.id == activeID
            && host.managedTabs[activeID]?.hasSettledInitialLoad == false
            && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// 単一タイルの暖気ロードと SPA ハイドレーション待機を完走させ、未選択のままなら凍結待機へ移行する (#162)。
    internal func awaitPrewarmSettlementAndPark(
        tabID: UUID,
        managed: ManagedWebTab,
        spaceID: UUID,
        perTabTimeout: Duration,
        hydrationSettleDelay: Duration
    ) async {
        guard let host else { return }
        let deadline = ContinuousClock.now + perTabTimeout

        let started = ContinuousClock.now

        // クロスホスト認証リダイレクト (#130) で `hasSettledInitialLoad` が再リセットされた場合も含め、
        // 最終ページの初回ロード完了＋SPA ハイドレーション安定化まで背面フルサイズ・非スロットルで待機する。
        while !Task.isCancelled
            && !host.isTabVisible(tabID)
            && host.managedTabs[tabID] === managed && prewarmingTabIDs.contains(tabID)
            && ContinuousClock.now < deadline {
            if !managed.hasSettledInitialLoad {
                try? await Task.sleep(for: .milliseconds(80))
                continue
            }
            if hydrationSettleDelay > .zero {
                let settleDeadline = min(deadline, ContinuousClock.now + hydrationSettleDelay)
                var redirectedDuringSettle = false
                while !Task.isCancelled
                    && !host.isTabVisible(tabID)
                    && host.managedTabs[tabID] === managed && prewarmingTabIDs.contains(tabID)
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

        guard host.managedTabs[tabID] === managed else { return }
        // ホバーが外れた場合などの打ち切りは、時間切れと区別して記録する。
        let cancelled = Task.isCancelled || !prewarmingTabIDs.contains(tabID)
        prewarmingTabIDs.remove(tabID)

        let elapsed = (ContinuousClock.now - started).components
        let elapsedMs = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        let outcome = host.isTabVisible(tabID) || managed.hasBeenActivatedByUser
            ? "prewarmSelected"
            : cancelled ? "prewarmCancelled"
            : (ContinuousClock.now < deadline && managed.hasSettledInitialLoad ? "prewarmLoaded" : "prewarmIncomplete")
        logBehavior("powerDecision", tabID: tabID, spaceID: spaceID, detail: "\(outcome) ms=\(elapsedMs)")

        if !host.isTabVisible(tabID), !managed.hasBeenActivatedByUser {
            if Task.isCancelled {
                await parkPrewarmedFavoriteTab(tabID: tabID, spaceID: spaceID, allowFreeze: false)
            } else {
                startFavoriteSettle(tabID: tabID, spaceID: spaceID)
            }
        }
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
        guard let host else { return 0 }
        let explicitOnly = requireOpenWindow && prewarmsOnlyExplicitTiles
        let defaultCap = requireOpenWindow && !explicitOnly
            ? effectiveMaxAutoPrewarmFavoriteCount
            : Self.maxAutoPrewarmFavoriteCount
        let resolvedMaxCount = maxCount ?? defaultCap
        guard host.powerSettings.prewarmFavoriteTabs, !host.stoppedTabsForWindowClose, resolvedMaxCount > 0 else { return 0 }
        if requireOpenWindow && host.openMainWindowCount == 0 {
            return 0
        }
        let resolvedSpaceID = spaceID ?? host.activeSpaceID
        guard let space = host.spaces.first(where: { $0.id == resolvedSpaceID && !$0.isArchived }) else {
            return 0
        }

        if requireOpenWindow {
            await waitForActiveTabInitialLoadBriefly()
            guard !Task.isCancelled, !host.stoppedTabsForWindowClose, host.openMainWindowCount > 0 else { return 0 }
        }

        let allowBatteryAlwaysOverflow = requireOpenWindow
            && maxCount == nil
            && host.powerSettings.adaptiveBatteryPowerSaving
            && host.systemPowerProfile.powerSource == .battery
            && !host.systemPowerProfile.isConstrainedPower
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
            effectiveHydrationDelay = defaultHydrationDelay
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
                      host.powerSettings.prewarmFavoriteTabs,
                      !host.stoppedTabsForWindowClose else {
                    break
                }
                if requireOpenWindow && effectiveMaxAutoPrewarmFavoriteCount == 0
                    && !(prewarmsOnlyExplicitTiles && tab.resolvedWarmupPolicy == .always) {
                    break
                }
                if requireOpenWindow, prewarmedCount >= effectiveMaxAutoPrewarmFavoriteCount,
                   tab.resolvedWarmupPolicy != .always { break }
                guard !host.isTabVisible(tab.id), !host.loadedTabIDs.contains(tab.id),
                      let liveTab = host.sharedFavorites.first(where: { $0.id == tab.id }),
                      liveTab.resolvedWarmupPolicy != .off else {
                    continue
                }

                prewarmingTabIDs.insert(liveTab.id)
                let managed = host.ensureManagedTab(for: liveTab, in: space)
                // Keep prewarming tabs silent until the user explicitly switches to them.
                if !host.isTabVisible(liveTab.id) {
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
    /// 一瞬横切るだけの誤爆を防ぐため `hoverDelay`（既定 100ms）連続滞在後に開始する。
    public func handleFavoriteTileHoverChanged(tabID: UUID, isHovered: Bool) {
        guard let host else { return }
        if !isHovered {
            if hoveredTabID == tabID {
                cancelHoverPrewarm()
            }
            return
        }

        guard host.powerSettings.hoverPrewarmFavorites,
              !host.stoppedTabsForWindowClose,
              !host.systemPowerProfile.isUnderThermalPressure,
              !host.isTabVisible(tabID),
              !host.loadedTabIDs.contains(tabID),
              let tab = host.sharedFavorites.first(where: { $0.id == tabID }),
              tab.url != nil,
              tab.resolvedWarmupPolicy != .off else {
            return
        }

        hoveredTabID = tabID
        hoverTask?.cancel()
        let delay = hoverDelay
        hoverTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, self.hoveredTabID == tabID else { return }
            await self.hoverPrewarmFavoriteTab(tabID)
        }
    }

    @discardableResult
    public func hoverPrewarmFavoriteTab(
        _ tabID: UUID,
        perTabTimeout: Duration = .seconds(12),
        postFinishHydrationDelay: Duration? = nil
    ) async -> Bool {
        guard let host else { return false }
        guard host.powerSettings.hoverPrewarmFavorites,
              !host.stoppedTabsForWindowClose,
              !host.systemPowerProfile.isUnderThermalPressure,
              !host.isTabVisible(tabID),
              !host.loadedTabIDs.contains(tabID),
              let liveTab = host.sharedFavorites.first(where: { $0.id == tabID }),
              liveTab.url != nil,
              liveTab.resolvedWarmupPolicy != .off else {
            return false
        }

        let space = host.activeSpace
        prewarmingTabIDs.insert(liveTab.id)
        let managed = host.ensureManagedTab(for: liveTab, in: space)
        if !host.isTabVisible(liveTab.id) {
            managed.setMediaPlaybackSuspended(true)
        }
        logBehavior("powerDecision", tabID: liveTab.id, spaceID: space.id, detail: "hoverPrewarmStarted")

        let hydrationDelay = postFinishHydrationDelay ?? (perTabTimeout < .seconds(1) ? .zero : defaultHydrationDelay)
        await awaitPrewarmSettlementAndPark(
            tabID: liveTab.id,
            managed: managed,
            spaceID: space.id,
            perTabTimeout: perTabTimeout,
            hydrationSettleDelay: hydrationDelay
        )
        return true
    }
}
