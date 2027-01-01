import AppKit
import WebKit

struct VideoMeasurement {
    let rect: CGRect
    let viewport: CGSize
    let progress: Double
    let paused: Bool
    let blocked: Bool

    init?(_ body: [String: Any]) {
        guard let b = body["bounds"] as? [Double], b.count == 6,
              b.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
              let progress = body["progress"] as? Double, progress.isFinite,
              let paused = body["paused"] as? Bool, let blocked = body["blocked"] as? Bool else { return nil }
        rect = CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
        viewport = CGSize(width: b[4], height: b[5])
        self.progress = progress
        self.paused = paused
        self.blocked = blocked
    }

    func crop(in size: CGSize) -> CGRect? {
        guard !blocked, size.width > 0, size.height > 0, viewport.width > 0, viewport.height > 0,
              rect.width >= 1, rect.height >= 1,
              CGRect(origin: .zero, size: viewport).intersects(rect) else { return nil }
        return CGRect(x: rect.minX * size.width / viewport.width, y: rect.minY * size.height / viewport.height,
                      width: rect.width * size.width / viewport.width, height: rect.height * size.height / viewport.height)
    }
}

// 反転座標のホストだけを拡縮する。WebView 自体はタブでの寸法を保つ。
private final class VideoViewport: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class VideoPanel: NSPanel {
    weak var store: BrowserStore?
    let card: VideoCard

    init(tab: ManagedWebTab, store: BrowserStore, crop: CGRect) {
        let screen = tab.webView.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let ratio = max(0.5, min(3, crop.width / crop.height))
        let w = min(360, 400 * ratio)
        let rect = NSRect(x: screen.maxX - w - 24, y: screen.minY + 24, width: w, height: w / ratio)
        card = VideoCard(tab: tab, store: store)
        super.init(contentRect: rect, styleMask: [.borderless, .resizable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.store = store
        setAccessibilityLabel(tab.runtime.title)
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = NSSize(width: ratio, height: 1)
        contentMinSize = NSSize(width: 180, height: 180 / ratio)
    }

    func present(crop: CGRect, measurement: VideoMeasurement, dock: NSView?) {
        guard let store, let surface = contentView else { return }
        let ratio = max(0.5, min(3, crop.width / crop.height))
        if store.videoAspect != ratio { store.videoAspect = ratio }
        if abs(contentAspectRatio.width / contentAspectRatio.height - ratio) > 0.001 {
            contentAspectRatio = NSSize(width: ratio, height: 1)
            contentMinSize = NSSize(width: 180, height: 180 / ratio)
            let w = min(frame.width, 440 * ratio)
            setContentSize(NSSize(width: w, height: w / ratio))
        }
        let target = dock ?? surface
        if card.superview !== target {
            if dock != nil { orderOut(nil) }
            card.removeFromSuperview()
            card.frame = target.bounds
            target.addSubview(card)
            card.setDocked(dock != nil)
        }
        card.isHidden = false
        card.update(crop: crop, measurement: measurement)
        if dock == nil && !isVisible { orderFront(nil) }
    }

    override func close() {
        if store?.videoPanel === self { store?.stopVideo() }
        super.close()
    }
}

final class VideoCard: NSView {
    private weak var store: BrowserStore?
    private let viewport = VideoViewport()
    private var crop = NSRect.zero
    private let overlay = NSView()
    private let site = NSButton()
    private let pin = NSButton()
    private let minimize = NSButton()
    private let dismiss = NSButton()
    private let back = NSButton()
    private let play = NSButton()
    private let forward = NSButton()
    private let progress = NSSlider()
    private var paused = false
    private var docked = false
    private var start: NSPoint?
    private var original = NSPoint.zero

    init(tab: ManagedWebTab, store: BrowserStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        viewport.clipsToBounds = true
        addSubview(viewport)
        let web = tab.webView
        let size = web.frame.size
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = true
        web.autoresizingMask = []
        web.frame = NSRect(origin: .zero, size: size)
        web.isHidden = false
        viewport.addSubview(web)
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.36).cgColor
        overlay.isHidden = true
        addSubview(overlay)
        configure(site, "arrow.up.left", L10n.tr("動画のタブに戻る"), #selector(goBack))
        site.title = " " + (tab.webView.url?.host ?? tab.runtime.title)
        site.font = .systemFont(ofSize: 12, weight: .medium)
        site.imagePosition = .imageLeading
        site.alignment = .left
        site.cell?.lineBreakMode = .byTruncatingTail
        configure(pin, "sidebar.left", L10n.tr("サイドバーに固定"), #selector(togglePin))
        configure(minimize, "minus", L10n.tr("しまう"), #selector(fold))
        configure(dismiss, "xmark", L10n.tr("閉じる"), #selector(stop))
        configure(back, "gobackward.15", L10n.tr("15秒戻る"), #selector(rewind))
        configure(play, "pause.fill", L10n.tr("一時停止"), #selector(togglePlay))
        configure(forward, "goforward.15", L10n.tr("15秒進む"), #selector(advance))
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        progress.trackFillColor = .white
        progress.isContinuous = false
        progress.target = self
        progress.action = #selector(seek)
        progress.setAccessibilityLabel(L10n.tr("再生位置"))
        overlay.addSubview(progress)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.isBordered = false
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.toolTip = label
        button.contentTintColor = .white
        button.target = self
        button.action = action
        overlay.addSubview(button)
    }

    func setDocked(_ value: Bool) {
        docked = value
        pin.toolTip = value ? L10n.tr("小窓に戻す") : L10n.tr("サイドバーに固定")
        pin.image = NSImage(systemSymbolName: value ? "pip.enter" : "sidebar.left", accessibilityDescription: pin.toolTip)
        overlay.isHidden = true
    }

    func update(crop: CGRect, measurement: VideoMeasurement) {
        if self.crop != crop {
            self.crop = crop
            needsLayout = true
        }
        if paused != measurement.paused {
            paused = measurement.paused
            play.toolTip = paused ? L10n.tr("再生") : L10n.tr("一時停止")
            play.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: play.toolTip)
        }
        progress.isHidden = measurement.progress < 0
        if progress.cell?.isHighlighted != true { progress.doubleValue = measurement.progress }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0, !crop.isEmpty else { return }
        let scale = min(w / crop.width, h / crop.height)
        let size = NSSize(width: crop.width * scale, height: crop.height * scale)
        viewport.frame = NSRect(x: (w - size.width) / 2, y: (h - size.height) / 2, width: size.width, height: size.height)
        viewport.bounds = crop
        overlay.frame = bounds
        let b: CGFloat = h < 130 ? 22 : 28
        for (i, button) in [dismiss, minimize, pin].enumerated() {
            button.frame = NSRect(x: w - 5 - CGFloat(i+1)*b, y: h-b-4, width: b, height: b)
        }
        site.frame = NSRect(x: 8, y: h-b-4, width: max(0, w-16-3*b), height: b)
        for (i, button) in [back, play, forward].enumerated() {
            let center = w/2 + CGFloat(i-1) * min(64, w/4)
            button.frame = NSRect(x: center-b/2-4, y: h/2-b/2-4, width: b+8, height: b+8)
            button.symbolConfiguration = .init(pointSize: button == play ? b*0.85 : b*0.67, weight: .medium)
        }
        progress.frame = NSRect(x: 10, y: 5, width: max(0, w-20), height: 18)
    }

    override func mouseEntered(with event: NSEvent) { overlay.isHidden = false }
    override func mouseExited(with event: NSEvent) { overlay.isHidden = true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if !overlay.isHidden, let hit = overlay.hitTest(local), hit !== overlay { return hit }
        return self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        if event.clickCount == 2 { goBack(); return }
        start = NSEvent.mouseLocation
        original = window?.frame.origin ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard !docked, let start, let panel = store?.videoPanel else { return }
        let p = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: original.x+p.x-start.x, y: original.y+p.y-start.y))
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let store else { return }
        let controls = [(site, "arrow.up.left"), (play, paused ? "play.fill" : "pause.fill"),
                        (back, "gobackward.15"), (forward, "goforward.15"),
                        (pin, docked ? "pip.enter" : "sidebar.left"), (minimize, "minus"), (dismiss, "xmark")]
        var entries = controls.map { button, symbol in
            ThemedContextMenuEntry.item(button.toolTip ?? "", systemImage: symbol) { [weak button] in
                guard let button, let action = button.action else { return }
                button.sendAction(action, to: button.target)
            }
        }
        entries += [.divider, .item(L10n.tr("ミニプレイヤーをオフにする"), systemImage: "pip.exit") { [weak self] in
            self?.disable()
        }]
        ThemedContextMenuPresenter.shared.show(entries: entries, theme: .from(store: store), at: event)
    }

    @objc private func disable() {
        UserDefaults.standard.set(false, forKey: "autoMiniPlayer")
        fold()
    }
    @objc private func togglePin() {
        guard let store else { return }
        store.videoPinned = !docked
        if store.videoPinned && !store.isSidebarVisible { store.toggleSidebar() }
        store.refreshVideoPanel()
    }
    @objc private func goBack() { store?.returnToVideo() }
    @objc private func fold() { store?.minimizeVideo() }
    @objc private func stop() { store?.stopVideo() }
    @objc private func rewind() { store?.controlBackgroundVideo(.back) }
    @objc private func advance() { store?.controlBackgroundVideo(.forward) }
    @objc private func togglePlay() { store?.controlBackgroundVideo(paused ? .play : .pause) }
    @objc private func seek() { store?.seekBackgroundVideo(to: progress.doubleValue) }
}
