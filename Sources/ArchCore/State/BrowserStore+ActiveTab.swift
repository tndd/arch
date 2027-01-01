import Foundation

extension BrowserStore {
    // MARK: - 表示タブの切り替え

    /// 表示中のタブが変わる操作の共通処理。`change` の前後を比べ、退いたタブを休ませ、現れたタブを起こす。
    /// 各操作で個別に書くと、どちらかを忘れて裏のタブが動き続ける。
    internal func changeActiveTab(_ change: () -> Void) {
        let previousID = activeTab?.id
        let previousSpaceID = activeSpaceID
        let visible = visibleTabIDs
        change()
        guard activeTab?.id != previousID else { return }
        settleVisibleTabs(since: visible)
        if let previousID, tab(withID: previousID) != nil {
            logBehavior("tabHidden", tabID: previousID, spaceID: previousSpaceID)
        }
        presentActiveTab()
    }

    /// 新しく表示されるタブを起こす。まだ読み込んでいないタブは画面側が読み込む。
    internal func presentActiveTab() {
        guard let tab = activeTab else { return }
        if contentReadyTabIDs.contains(tab.id) {
            heldDisplayTabID = tab.id
        }
        logBehavior("tabShown", tabID: tab.id, spaceID: activeSpaceID, url: tab.urlString, title: tab.title)
        resumeActiveTabIfNeeded()
    }
}
