import Foundation

extension BrowserStore {
    // MARK: - 分割表示

    /// いま画面に出ている分割。組の外のタブを見ている間は nil で、組のタブへ戻るとまた並ぶ。
    public var activeSplit: TabSplit? {
        let space = activeSpace
        guard let split = space.split, let activeID = space.activeTabID, split.contains(activeID),
              [split.leadingID, split.trailingID].allSatisfy({ id in
                  space.tabs.contains { $0.id == id } || sharedFavorites.contains { $0.id == id }
              }) else { return nil }
        return split
    }

    /// 画面に出ているタブ。休止や省電力の対象から外す。
    public var visibleTabIDs: Set<UUID> {
        if let split = activeSplit { return [split.leadingID, split.trailingID] }
        return activeTab.map { [$0.id] } ?? []
    }

    public func isTabVisible(_ id: UUID) -> Bool {
        activeTab?.id == id || activeSplit?.contains(id) == true
    }

    /// 表示中のタブの右に、別のタブを並べる。
    public func openSplit(with tabID: UUID) {
        guard let activeID = activeTab?.id, activeID != tabID,
              activeSpace.tabs.contains(where: { $0.id == tabID }) || sharedFavorites.contains(where: { $0.id == tabID })
        else { return }
        let before = visibleTabIDs
        activeSpace.split = TabSplit(leadingID: activeID, trailingID: tabID)
        settleVisibleTabs(since: before)
        scheduleSave()
    }

    /// 入力した URL や検索語を、新しいタブとして右に並べる。
    public func openInputInSplit(_ input: String) {
        guard let url = URLResolver.resolve(input) else { return }
        guard activeTab != nil else {
            openTab(url: url)
            return
        }
        openSplit(with: openTab(url: url, activate: false).id)
    }

    /// 分割をやめ、操作中の側だけを残す。
    public func closeSplit() {
        let before = visibleTabIDs
        activeSpace.split = nil
        settleVisibleTabs(since: before)
        scheduleSave()
    }

    public func toggleSplit() {
        if activeSplit != nil {
            closeSplit()
        } else if activeTab != nil {
            presentCommandBar(mode: .splitView)
        }
    }

    public func focusOtherSplitPane() {
        guard let activeID = activeTab?.id, let partner = activeSplit?.partner(of: activeID) else { return }
        selectTab(partner)
        managedTabs[partner]?.focusWebView()
    }

    public func setSplitRatio(_ ratio: Double) {
        guard activeSpace.split != nil else { return }
        activeSpace.split?.ratio = min(TabSplit.ratioRange.upperBound, max(TabSplit.ratioRange.lowerBound, ratio))
        scheduleSave()
    }

    /// 閉じた、または休止へ戻したタブを組から外す。
    internal func removeFromSplits(_ tabID: UUID) {
        for index in spaces.indices where spaces[index].split?.contains(tabID) == true {
            spaces[index].split = nil
        }
    }

    /// `before` から画面に出るタブが変わったぶんを反映する。操作中のタブ自身は呼び出し側が起こす。
    internal func settleVisibleTabs(since before: Set<UUID>, alreadyHandled: UUID? = nil) {
        let visible = visibleTabIDs
        for id in before.subtracting(visible) where id != alreadyHandled && tab(withID: id) != nil {
            suspendBackgroundedTab(id, at: Date())
        }
        for id in visible.subtracting(before) where id != activeTab?.id {
            wakeSplitPartner(id)
        }
    }

    internal func wakeSplitPartner(_ id: UUID) {
        guard let tab = tab(withID: id) else { return }
        if backgroundVideoID == id { endBackgroundVideo() }
        prewarmingFavoriteTabIDs.remove(id)
        warmFrozenTabIDs.remove(id)
        let managed = ensureManagedTab(for: tab, in: activeSpace)
        managed.markActivatedByUser()
        tabActivity[id].isSilentlyBackgrounded = false
        tabActivity[id].isAnimationFrozen = false
        touchLastAccessed(tabID: id, at: Date())
        scheduleDisplayHoldFallbackIfNeeded(for: id)
        managed.setBackgroundPowerState(false, settings: effectiveExperimentalSettings)
        managed.setMediaPlaybackSuspended(false)
    }

    /// 分割の片側に出す WebView。読み込み前でも返す。画面に載せないと読み込みが進まないため。
    internal func splitPane(_ id: UUID) -> ManagedWebTab? {
        loadedTabIDs.contains(id) ? managedTabs[id] : nil
    }
}
