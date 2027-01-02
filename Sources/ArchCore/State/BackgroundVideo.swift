import AppKit
import Observation

enum VideoAction: String {
    case watch, inline, pause, play
    case back = "-15"
    case forward = "15"
}

/// 別のタブへ移っても続く動画。小窓の表示と、ページの動画への操作を受け持つ。
@MainActor
@Observable
internal final class BackgroundVideo {
    var tabID: UUID?
    var isMinimized = false
    var isPinned = false
    var aspect: CGFloat = 16.0 / 9
    @ObservationIgnored weak var dock: NSView?
    @ObservationIgnored var panel: VideoPanel?
    @ObservationIgnored private var panelTask: Task<Void, Never>?
    @ObservationIgnored weak var store: BrowserStore?

    func control(_ action: VideoAction) {
        // 非表示起因で WebKit が止めた無音動画に対し「再生」が押された場合は小窓を再表示して再開する (#139)。
        if action == .play, isMinimized, let id = tabID,
           store?.managedTabs[id]?.runtime.isVideoPausedByVisibility == true {
            isMinimized = false
            refreshPanel()
            return
        }
        sendVideoCommand(action.rawValue)
    }

    func seek(to fraction: Double) {
        guard fraction.isFinite else { return }
        sendVideoCommand("seek:\(min(1, max(0, fraction)))")
    }

    private func sendVideoCommand(_ command: String) {
        guard let id = tabID, let tab = store?.managedTabs[id],
              !WebKitSPI.isSuspendedOrSuspending(tab.webView) else { return }
        tab.evaluateClientScriptWhenResumed("window.__archVideoAction?.('\(command)')")
    }

    func schedulePanel(for id: UUID) {
        panelTask?.cancel()
        panelTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.tabID == id else { return }
            self.panelTask = nil
            self.refreshPanel()
        }
    }

    func refreshPanel() {
        guard let store, !store.isFullScreenTransitionInProgress, !store.stoppedTabsForWindowClose,
              let id = tabID, store.activeTab?.id != id, let tab = store.managedTabs[id],
              panelTask == nil, !isMinimized, tab.webView.fullscreenState == .notInFullscreen,
              !WebKitSPI.isSuspendedOrSuspending(tab.webView),
              let measurement = tab.videoMeasurement else { return }
        guard let crop = measurement.crop(in: tab.webView.frame.size) else {
            panel?.orderOut(nil)
            panel?.card.isHidden = true
            return
        }
        // SwiftUIが固定先を再構築する間も浮動ウィンドウへ戻さない。
        let wantsDock = isPinned && store.isSidebarVisible
        if wantsDock && dock == nil {
            panel?.orderOut(nil)
            return
        }
        if panel == nil {
            panel = VideoPanel(tab: tab, store: store, crop: crop)
        }
        panel?.present(crop: crop, measurement: measurement, dock: wantsDock ? dock : nil)
    }

    func minimize() {
        isMinimized = true
        panel?.orderOut(nil)
        panel?.card.removeFromSuperview()
    }

    func stop() {
        control(.pause)
        end()
    }

    func returnToTab() {
        guard let store, let id = tabID else { return }
        store.selectTab(id, inSpaceID: store.spaceID(ofTab: id))
    }

    func end() {
        panelTask?.cancel()
        panelTask = nil
        if let panel {
            self.panel = nil
            panel.orderOut(nil)
            panel.card.removeFromSuperview()
            panel.contentView = nil
        }
        control(.inline)
        if let id = tabID { store?.managedTabs[id]?.videoMeasurement = nil }
        tabID = nil
        isMinimized = false
    }
}
