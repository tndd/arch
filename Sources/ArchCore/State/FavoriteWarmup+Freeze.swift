import Foundation
@preconcurrency import WebKit

// MARK: - 凍結の見極めと、メモリが足りないときの解放

extension FavoriteWarmup {
    /// 凍結前の確認は時間がかかるため、次のタイルの暖気を待たせずに別のタスクで進める。
    internal func startFavoriteSettle(tabID: UUID, spaceID: UUID) {
        guard let host else { return }
        host.tabActivity[tabID].favoriteSettleTask?.cancel()
        // 待つ間もウィンドウに載せたままにして、描画と読み込みを止めない。
        prewarmingTabIDs.insert(tabID)
        host.tabActivity[tabID].favoriteSettleTask = Task { @MainActor [weak self] in
            await self?.parkPrewarmedFavoriteTab(tabID: tabID, spaceID: spaceID)
            guard let self, !Task.isCancelled else { return }
            self.prewarmingTabIDs.remove(tabID)
            self.host?.tabActivity[tabID].favoriteSettleTask = nil
        }
    }

    /// 凍結してよい状態になるまで待つ。戻り値は見送る理由で、nil なら凍結できる。
    /// 読み込みとスクリプトが終わり、画面が白紙でないまま変化せず、通信も止まっていることを条件にする。
    internal func waitForFavoriteToSettle(tabID: UUID, managed: ManagedWebTab) async -> String? {
        guard let host else { return "cancelled" }
        managed.startNetworkActivityTracking()
        let deadline = ContinuousClock.now + settleTimeout
        var reference: PageFingerprint?
        var stableSince = ContinuousClock.now
        while true {
            guard !Task.isCancelled else { return "cancelled" }
            if host.isTabVisible(tabID) || managed.hasBeenActivatedByUser { return "selected" }
            guard host.managedTabs[tabID] === managed, canFreezeFavorite(tabID) else { return "notEligible" }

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
                    if ContinuousClock.now - stableSince < screenStableDuration {
                        waiting = "screenChanging"
                    } else if !managed.isNetworkQuiet(for: networkQuietDuration) {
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
                host.tabActivity[tabID].favoriteSettleFailedAt = Date()
                return waiting
            }
            try? await Task.sleep(for: settlePollInterval)
        }
    }

    internal func canFreezeFavorite(_ id: UUID) -> Bool {
        guard let host else { return false }
        return host.powerSettings.freezePrewarmedFavorites && host.effectiveExperimentalSettings.masterSPIEnabled
            && !host.isTabVisible(id) && host.video.tabID != id
            && host.sharedFavorites.contains { $0.id == id && $0.resolvedWarmupPolicy != .off }
    }

    // WebKit の完了を待つ間に選択や設定が変わった場合は休止を取り消す。
    internal func acceptFavoriteFreeze(_ id: UUID, managed: ManagedWebTab) -> Bool {
        guard let host else { return false }
        guard host.managedTabs[id] === managed else { return false }
        guard canFreezeFavorite(id), !Task.isCancelled else {
            WebKitSPI.ensureResumed(managed.webView) {}
            return false
        }
        return true
    }

    /// 総スイッチや SPI のセーフモードで凍結が使えない場合は false (#184)。
    public var isFavoriteFreezeAvailable: Bool {
        guard let host else { return false }
        return host.effectiveExperimentalSettings.masterSPIEnabled && !WebKitSPI.isSafeModeActive
    }

    internal func freezeSkipReason(tabID: UUID, managed: ManagedWebTab, allowFreeze: Bool) -> String? {
        guard let host else { return "cancelled" }
        if !isFavoriteFreezeAvailable { return "spiUnavailable" }
        if !host.powerSettings.freezePrewarmedFavorites { return "freezeDisabled" }
        if !allowFreeze { return "cancelled" }
        if !canFreezeFavorite(tabID) { return "notEligible" }
        if isAudibleTab(tabID) { return "audible" }
        return nil
    }

    /// 暖気完了後の未選択タイルを Warm-and-Freeze（`_suspendPage:` 凍結待機）または通常の背景省電力状態へ移行する (#162)。
    internal func parkPrewarmedFavoriteTab(tabID: UUID, spaceID: UUID, allowFreeze: Bool = true) async {
        guard let host else { return }
        guard !host.isTabVisible(tabID),
              tabID != host.video.tabID,
              let managed = host.managedTabs[tabID] else {
            return
        }
        host.tabActivity[tabID].isSilentlyBackgrounded = true

        let effective = host.effectiveExperimentalSettings
        let started = ContinuousClock.now
        var skipReason = freezeSkipReason(tabID: tabID, managed: managed, allowFreeze: allowFreeze)
        if skipReason == nil {
            skipReason = await waitForFavoriteToSettle(tabID: tabID, managed: managed)
            // 待つ間に開かれたタイルは、選択側の処理に任せる。
            if skipReason == "selected" { return }
        }
        // 確認を待つ間に選択や設定が変わっていないかを見直す。
        guard !host.isTabVisible(tabID), host.video.tabID != tabID, host.managedTabs[tabID] === managed else { return }
        if skipReason == nil {
            skipReason = freezeSkipReason(tabID: tabID, managed: managed, allowFreeze: allowFreeze)
        }
        if skipReason == nil {
            let frozen = await managed.freezeForWarmStandby(settings: effective)
            if frozen {
                guard acceptFavoriteFreeze(tabID, managed: managed) else { return }
                frozenTabIDs.insert(tabID)
                host.tabActivity[tabID].favoriteSettleFailedAt = nil
                let waited = (ContinuousClock.now - started).components
                logBehavior("powerDecision", tabID: tabID, spaceID: spaceID,
                            detail: "prewarmFrozen settleMs=\(waited.seconds * 1000 + waited.attoseconds / 1_000_000_000_000_000)")
                evictExcessWarmFrozenFavoritesIfNeeded(protecting: tabID)
                return
            }
            guard !host.isTabVisible(tabID), host.video.tabID != tabID,
                  host.managedTabs[tabID] === managed else { return }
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

    // MARK: - Idle Favorite Re-Freeze & Memory Pressure Guard (#162)

    /// 使用後にバックグラウンドへ回ったタイルが一定時間アイドルになったら、再び凍結待機へ戻す (#162)。
    /// 音声再生中や AI ストリーミング生成中は安全に除外する。
    @discardableResult
    public func refreezeIdleFavoriteTabsIfNeeded(now: Date = Date()) async -> Int {
        guard let host else { return 0 }
        let effective = host.effectiveExperimentalSettings
        guard host.powerSettings.freezePrewarmedFavorites,
              effective.masterSPIEnabled,
              !WebKitSPI.isSafeModeActive else {
            return 0
        }
        let visibleIDs = host.visibleTabIDs
        var frozenCount = 0

        for tab in host.sharedFavorites {
            let tabID = tab.id
            guard !visibleIDs.contains(tabID),
                  tab.resolvedWarmupPolicy != .off,
                  tabID != host.video.tabID,
                  !prewarmingTabIDs.contains(tabID),
                  !frozenTabIDs.contains(tabID),
                  let managed = host.managedTabs[tabID],
                  managed.hasSettledInitialLoad,
                  !managed.webView.isLoading,
                  !WebKitSPI.isSuspendedOrSuspending(managed.webView),
                  now.timeIntervalSince(tab.lastAccessedAt) >= refreezeIdleInterval else {
                continue
            }
            // 一度も開いていないタイルは、暖気直後と同じ確認をしてから凍結する。
            // 収まらなかったページを撮り続けないよう、次の確認は 10 分空ける。
            if !managed.hasBeenActivatedByUser {
                if host.tabActivity[tabID].favoriteSettleFailedAt.map({ now.timeIntervalSince($0) >= 600 }) ?? true {
                    startFavoriteSettle(tabID: tabID, spaceID: host.spaceID(ofTab: tabID) ?? host.activeSpaceID)
                }
                continue
            }
            if !managed.isNetworkQuiet(for: networkQuietDuration) { continue }
            if await host.isAudibleTabAsync(tabID, now: now) { continue }
            if await managed.hasPendingScriptWork() { continue }
            if await managed.isLikelyGeneratingInteractiveResponse() { continue }
            guard !Task.isCancelled,
                  canFreezeFavorite(tabID),
                  host.tab(withID: tabID)?.lastAccessedAt == tab.lastAccessedAt,
                  host.managedTabs[tabID] === managed else {
                continue
            }
            if await managed.freezeForWarmStandby(settings: effective),
               acceptFavoriteFreeze(tabID, managed: managed) {
                frozenTabIDs.insert(tabID)
                host.tabActivity[tabID].isSilentlyBackgrounded = true
                logBehavior("powerDecision", tabID: tabID, spaceID: host.spaceID(ofTab: tabID), detail: "favoriteRefrozen")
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
        guard let host else { return 0 }
        let cap = effectiveMaxWarmFrozenFavoriteCount
        guard frozenTabIDs.count > cap else { return 0 }
        let visibleIDs = host.visibleTabIDs

        let candidates = host.sharedFavorites
            .filter { tab in
                frozenTabIDs.contains(tab.id)
                    && !visibleIDs.contains(tab.id)
                    && tab.id != protectedTabID
                    && tab.id != host.video.tabID
                    && tab.resolvedWarmupPolicy != .always
            }
            .sorted { $0.lastAccessedAt < $1.lastAccessedAt }

        var evicted = 0
        for victim in candidates where frozenTabIDs.count > cap {
            host.unloadWebView(for: victim.id, reason: "warmFrozenCapEvicted")
            evicted += 1
        }
        return evicted
    }

    /// macOS カーネルのメモリ圧迫通知に応じて、凍結待機中の裏タイルを LRU 順で安全に解放する (#162)。
    /// `warning`: 非 `.always` を優先して凍結タイルの半数（最低 1 件）を解放。
    /// `critical`: アクティブ・音声再生中を除く全凍結タイルを解放。
    @discardableResult
    internal func releaseFrozenTabs(for level: SystemMemoryPressureLevel) -> Int {
        guard let host else { return 0 }
        let visibleIDs = host.visibleTabIDs
        let frozenTabs = host.sharedFavorites
            .filter { tab in
                frozenTabIDs.contains(tab.id)
                    && !visibleIDs.contains(tab.id)
                    && tab.id != host.video.tabID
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
            host.unloadWebView(for: victim.id, reason: "memoryPressure_\(level.rawValue)")
            evicted += 1
        }
        if evicted > 0 {
            logBehavior("powerDecision", detail: "memoryPressureEvicted count=\(evicted) level=\(level.rawValue)")
        }
        return evicted
    }
}
