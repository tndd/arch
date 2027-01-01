import AppKit
import SwiftUI

enum VideoAction: String {
    case watch, inline, pause, play
    case back = "-15"
    case forward = "15"
}

extension BrowserStore {
    func controlBackgroundVideo(_ action: VideoAction) {
        // 非表示起因で WebKit が止めた無音動画に対し「再生」が押された場合は小窓を再表示して再開する (#139)。
        if action == .play, videoMinimized, let id = backgroundVideoID,
           managedTabs[id]?.runtime.isVideoPausedByVisibility == true {
            videoMinimized = false
            refreshVideoPanel()
            return
        }
        sendVideoCommand(action.rawValue)
    }

    func seekBackgroundVideo(to fraction: Double) {
        guard fraction.isFinite else { return }
        sendVideoCommand("seek:\(min(1, max(0, fraction)))")
    }

    private func sendVideoCommand(_ command: String) {
        guard let id = backgroundVideoID, let tab = managedTabs[id],
              !WebKitSPI.isSuspendedOrSuspending(tab.webView) else { return }
        tab.evaluateClientScriptWhenResumed("window.__archVideoAction?.('\(command)')")
    }

    func scheduleVideoPanel(for id: UUID) {
        videoPanelTask?.cancel()
        videoPanelTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.backgroundVideoID == id else { return }
            self.videoPanelTask = nil
            self.refreshVideoPanel()
        }
    }

    func refreshVideoPanel() {
        guard !isFullScreenTransitionInProgress, !stoppedTabsForWindowClose,
              let id = backgroundVideoID, activeTab?.id != id, let tab = managedTabs[id],
              videoPanelTask == nil, !videoMinimized, tab.webView.fullscreenState == .notInFullscreen,
              !WebKitSPI.isSuspendedOrSuspending(tab.webView),
              let measurement = tab.videoMeasurement else { return }
        guard let crop = measurement.crop(in: tab.webView.frame.size) else {
            videoPanel?.orderOut(nil)
            videoPanel?.card.isHidden = true
            return
        }
        // SwiftUIが固定先を再構築する間も浮動ウィンドウへ戻さない。
        let wantsDock = videoPinned && isSidebarVisible
        if wantsDock && videoDock == nil {
            videoPanel?.orderOut(nil)
            return
        }
        if videoPanel == nil {
            videoPanel = VideoPanel(tab: tab, store: self, crop: crop)
        }
        videoPanel?.present(crop: crop, measurement: measurement, dock: wantsDock ? videoDock : nil)
    }

    func minimizeVideo() {
        videoMinimized = true
        videoPanel?.orderOut(nil)
        videoPanel?.card.removeFromSuperview()
    }

    func stopVideo() {
        controlBackgroundVideo(.pause)
        endBackgroundVideo()
    }

    func returnToVideo() {
        guard let id = backgroundVideoID else { return }
        selectTab(id, inSpaceID: spaceID(ofTab: id))
    }

    func endBackgroundVideo() {
        videoPanelTask?.cancel()
        videoPanelTask = nil
        if let panel = videoPanel {
            videoPanel = nil
            panel.orderOut(nil)
            panel.card.removeFromSuperview()
            panel.contentView = nil
        }
        controlBackgroundVideo(.inline)
        if let id = backgroundVideoID { managedTabs[id]?.videoMeasurement = nil }
        backgroundVideoID = nil
        videoMinimized = false
    }
}

private final class VideoDockHost: NSView {
    weak var store: BrowserStore?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        store?.videoDock = self
        DispatchQueue.main.async { [weak self] in self?.store?.refreshVideoPanel() }
    }
}

private struct VideoDock: NSViewRepresentable {
    let store: BrowserStore
    func makeNSView(context: Context) -> NSView {
        let dock = VideoDockHost()
        dock.store = store
        return dock
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak store] in store?.refreshVideoPanel() }
    }
}

struct BackgroundVideoControls: View {
    let store: BrowserStore
    @AppStorage("autoMiniPlayer") private var enabled = true

    var body: some View {
        if let id = store.backgroundVideoID, id != store.activeTab?.id,
           let runtime = store.runtimeState(for: id) {
            VStack(spacing: 4) {
                if store.videoPinned && !store.videoMinimized && store.isSidebarVisible {
                    VideoDock(store: store)
                        .frame(height: min(214, (store.sidebarWidth - 16) / max(0.5, store.videoAspect)))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                HStack(spacing: 3) {
                    Button { store.returnToVideo() } label: {
                        Text(runtime.title).lineLimit(1).font(.caption)
                    }
                    .help(L10n.tr("動画のタブに戻る"))
                    Spacer(minLength: 0)
                    if store.videoMinimized {
                        Button {
                            store.videoMinimized = false
                            store.refreshVideoPanel()
                        } label: { Image(systemName: "pip.enter") }
                        .help(L10n.tr("小窓を再表示"))
                    }
                    control(.back, "gobackward.15", L10n.tr("15秒戻る"))
                    if runtime.isPlayingVideo {
                        control(.pause, "pause.fill", L10n.tr("一時停止"))
                    } else {
                        control(.play, "play.fill", L10n.tr("再生"))
                    }
                    control(.forward, "goforward.15", L10n.tr("15秒進む"))
                }
                .buttonStyle(.plain)
                .padding(6)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .themedContextMenu(theme: { .from(store: store) }, entries: {
                    [
                        .item(L10n.tr("ミニプレイヤーを自動表示"), isChecked: enabled) { enabled.toggle() },
                        .item(L10n.tr("閉じる"), systemImage: "xmark") { store.stopVideo() }
                    ]
                })
            }
        }
    }

    private func control(_ action: VideoAction, _ symbol: String, _ label: String) -> some View {
        Button { store.controlBackgroundVideo(action) } label: {
            Image(systemName: symbol).frame(width: 22, height: 24)
        }
        .help(label)
        .accessibilityLabel(label)
    }
}
