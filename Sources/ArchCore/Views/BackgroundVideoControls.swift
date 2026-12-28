import AppKit
import SwiftUI

@MainActor
final class VideoPanel: NSPanel {
    weak var store: BrowserStore?

    init(tab: ManagedWebTab, store: BrowserStore) {
        let visible = tab.webView.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let rect = NSRect(x: visible.maxX - 384, y: visible.minY + 24, width: 360, height: 202.5)
        super.init(contentRect: rect, styleMask: [.borderless, .resizable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.store = store
        setAccessibilityLabel(tab.runtime.title)
        hasShadow = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = NSSize(width: 16, height: 9)
        contentMinSize = NSSize(width: 240, height: 135)
        let host = OpaqueWebHostNSView(cornerRadius: 0)
        let surface = VideoPanelSurface(frame: NSRect(origin: .zero, size: rect.size))
        contentView = surface
        host.frame = surface.bounds
        host.autoresizingMask = [.width, .height]
        surface.addSubview(host, positioned: .below, relativeTo: nil)
        host.displayWebView(tab.webView)
        orderFront(nil)
    }

    override func close() {
        if store?.videoPanel === self {
            store?.controlBackgroundVideo(.pause)
            store?.endBackgroundVideo()
        }
        super.close()
    }
}

// 動画の上をドラッグ可能にし、ポインタがある間だけ右上に閉じる操作を出す。
private final class VideoPanelSurface: NSView {
    private let dismiss = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        dismiss.frame = NSRect(x: frame.width - 34, y: frame.height - 34, width: 26, height: 26)
        dismiss.autoresizingMask = [.minXMargin, .minYMargin]
        dismiss.isBordered = false
        dismiss.title = ""
        dismiss.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "小窓を閉じる")
        dismiss.contentTintColor = .white
        dismiss.wantsLayer = true
        dismiss.layer?.cornerRadius = 13
        dismiss.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        dismiss.target = self
        dismiss.action = #selector(closePanel)
        dismiss.isHidden = true
        addSubview(dismiss)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { dismiss.isHidden = false }
    override func mouseExited(with event: NSEvent) { dismiss.isHidden = true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return !dismiss.isHidden && dismiss.frame.contains(local) ? dismiss : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    @objc private func closePanel() { window?.close() }
}

enum VideoAction: String {
    case float, inline, pause, play
    case back = "-10"
    case forward = "10"
}

extension BrowserStore {
    func controlBackgroundVideo(_ action: VideoAction) {
        guard let id = backgroundVideoID, let tab = managedTabs[id],
              !WebKitSPI.isSuspendedOrSuspending(tab.webView) else { return }
        tab.evaluateClientScriptWhenResumed("window.__archVideoAction?.('\(action.rawValue)')")
    }

    // macOSのWKWebViewではネイティブPiPが利用できない場合がある。
    // 動画の再取得はせず、再生中のWebViewをそのまま移す。
    func scheduleVideoPanel(for id: UUID) {
        videoPanelTask?.cancel()
        videoPanelTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.backgroundVideoID == id,
                  self.activeTab?.id != id, let tab = self.managedTabs[id],
                  !self.stoppedTabsForWindowClose else { return }
            let mode = try? await tab.evaluateJSInClientWorld("window.__archVideoAction?.('panel')", wakeIfSuspended: false)
            guard !Task.isCancelled, self.backgroundVideoID == id, mode == "panel" else { return }
            self.videoPanel = VideoPanel(tab: tab, store: self)
        }
    }

    func endBackgroundVideo() {
        videoPanelTask?.cancel()
        videoPanelTask = nil
        if let panel = videoPanel {
            videoPanel = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        controlBackgroundVideo(.inline)
        backgroundVideoID = nil
    }
}

struct BackgroundVideoControls: View {
    let store: BrowserStore

    var body: some View {
        if let id = store.backgroundVideoID, id != store.activeTab?.id,
           let runtime = store.runtimeState(for: id) {
            HStack(spacing: 6) {
                Button { store.selectTab(id) } label: {
                    Text(runtime.title).lineLimit(1).font(.caption)
                }
                .help("動画のタブに戻る")
                Spacer(minLength: 0)
                control(.back, "gobackward.10", "10秒戻る")
                if runtime.isPlayingVideo {
                    control(.pause, "pause.fill", "一時停止")
                } else {
                    control(.play, "play.fill", "再生")
                }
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
        } label: {
            Image(systemName: symbol).frame(width: 22, height: 24)
        }
        .help(label)
        .accessibilityLabel(label)
    }
}
