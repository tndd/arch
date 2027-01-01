import AppKit
import SwiftUI

private final class VideoDockHost: NSView {
    weak var store: BrowserStore?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        store?.video.dock = self
        DispatchQueue.main.async { [weak self] in self?.store?.video.refreshPanel() }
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
        DispatchQueue.main.async { [weak store] in store?.video.refreshPanel() }
    }
}

struct BackgroundVideoControls: View {
    let store: BrowserStore
    @AppStorage("autoMiniPlayer") private var enabled = true

    var body: some View {
        if let id = store.video.tabID, id != store.activeTab?.id,
           let runtime = store.runtimeState(for: id) {
            VStack(spacing: 4) {
                if store.video.isPinned && !store.video.isMinimized && store.isSidebarVisible {
                    VideoDock(store: store)
                        .frame(height: min(214, (store.sidebarWidth - 16) / max(0.5, store.video.aspect)))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                HStack(spacing: 3) {
                    Button { store.video.returnToTab() } label: {
                        Text(runtime.title).lineLimit(1).font(.caption)
                    }
                    .help(L10n.tr("動画のタブに戻る"))
                    Spacer(minLength: 0)
                    if store.video.isMinimized {
                        Button {
                            store.video.isMinimized = false
                            store.video.refreshPanel()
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
                        .item(L10n.tr("閉じる"), systemImage: "xmark") { store.video.stop() }
                    ]
                })
            }
        }
    }

    private func control(_ action: VideoAction, _ symbol: String, _ label: String) -> some View {
        Button { store.video.control(action) } label: {
            Image(systemName: symbol).frame(width: 22, height: 24)
        }
        .help(label)
        .accessibilityLabel(label)
    }
}
