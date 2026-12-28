import SwiftUI

enum VideoAction: String {
    case float, inline, pause
    case back = "-10"
    case forward = "10"
}

extension BrowserStore {
    func controlBackgroundVideo(_ action: VideoAction) {
        guard let id = backgroundVideoID, let tab = managedTabs[id],
              !WebKitSPI.isSuspendedOrSuspending(tab.webView) else { return }
        tab.evaluateClientScriptWhenResumed("window.__archVideoAction?.('\(action.rawValue)')")
    }

    func endBackgroundVideo() {
        controlBackgroundVideo(.inline)
        backgroundVideoID = nil
    }
}

struct BackgroundVideoControls: View {
    let store: BrowserStore

    var body: some View {
        if let id = store.backgroundVideoID, id != store.activeTab?.id,
           let runtime = store.runtimeState(for: id), runtime.isPlayingVideo {
            HStack(spacing: 6) {
                Button { store.selectTab(id) } label: {
                    Text(runtime.title).lineLimit(1).font(.caption)
                }
                .help("動画のタブに戻る")
                Spacer(minLength: 0)
                control(.back, "gobackward.10", "10秒戻る")
                control(.pause, "pause.fill", "一時停止")
                control(.forward, "goforward.10", "10秒進む")
            }
            .buttonStyle(.plain)
            .padding(8)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func control(_ action: VideoAction, _ symbol: String, _ label: String) -> some View {
        Button {
            store.controlBackgroundVideo(action)
            if action == .pause { store.endBackgroundVideo() }
        } label: {
            Image(systemName: symbol).frame(width: 22, height: 24)
        }
        .help(label)
        .accessibilityLabel(label)
    }
}
