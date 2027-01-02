import AppKit
import SwiftUI

/// ライブラリのパネルを載せ、レイヤーだけを動かして開閉する土台 (#200)。
///
/// パネルの行は作り直さず、横移動と背後の暗さを Core Animation に任せる。
internal struct LibraryDrawerStage: NSViewRepresentable {
    let store: BrowserStore
    let drawer: LibraryDrawerGestureState
    let isPrepared: Bool

    func makeNSView(context: Context) -> LibraryDrawerStageNSView {
        LibraryDrawerStageNSView(store: store, drawer: drawer, isPrepared: isPrepared)
    }

    func updateNSView(_ nsView: LibraryDrawerStageNSView, context: Context) {
        if nsView.model.isPrepared != isPrepared { nsView.model.isPrepared = isPrepared }
    }

    static func dismantleNSView(_ nsView: LibraryDrawerStageNSView, coordinator: ()) {
        nsView.detach()
    }
}

@Observable
@MainActor
internal final class LibraryDrawerPanelModel {
    /// 開く前の、見えない状態で用意しているパネル。
    var isPrepared: Bool
    /// 用意中と開く途中は、アイコンの取得で行を更新しない。
    var usesCachedIconsOnly: Bool

    init(isPrepared: Bool) {
        self.isPrepared = isPrepared
        usesCachedIconsOnly = isPrepared
    }
}

private struct LibraryDrawerPanelRoot: View {
    let store: BrowserStore
    let drawer: LibraryDrawerGestureState
    let model: LibraryDrawerPanelModel

    var body: some View {
        LibraryDrawerView(store: store, drawerGestureState: drawer, preparingHistory: model.isPrepared)
            .environment(\.faviconCacheOnly, model.usesCachedIconsOnly)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

internal final class LibraryDrawerStageNSView: NSView {
    private static let slideKey = "drawerSlide"
    private static let hostWidth = LibraryDrawerAnimation.width(of: .history) + LibraryDrawerAnimation.shadowWidth

    let model: LibraryDrawerPanelModel
    private let store: BrowserStore
    private let drawer: LibraryDrawerGestureState
    private let dim = LibraryDrawerDimView()
    private let panel: NSHostingView<LibraryDrawerPanelRoot>
    /// 見えない間は画面の外に置き、下のサイドバーの操作やホバーを奪わない。
    private var isParked = true
    private var placement = Placement.rest

    init(store: BrowserStore, drawer: LibraryDrawerGestureState, isPrepared: Bool) {
        self.store = store
        self.drawer = drawer
        model = LibraryDrawerPanelModel(isPrepared: isPrepared)
        panel = NSHostingView(rootView: LibraryDrawerPanelRoot(store: store, drawer: drawer, model: model))
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        dim.alphaValue = 0
        dim.onClick = { [store] in store.isHistoryDrawerPresented = false }
        panel.sizingOptions = []
        panel.safeAreaRegions = []
        panel.wantsLayer = true
        addSubview(dim)
        addSubview(panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private var travel: CGFloat { LibraryDrawerAnimation.travel(of: store.activeLibrarySection) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // 表示中の更新を終えてから、待っている開閉を始める。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.drawer.attach(self)
        }
    }

    func detach() {
        drawer.detach(self)
    }

    override func layout() {
        super.layout()
        placeViews()
    }

    private func placeViews() {
        if dim.frame != bounds { dim.frame = bounds }
        let frame = NSRect(x: isParked ? -Self.hostWidth : 0, y: 0, width: Self.hostWidth, height: bounds.height)
        if panel.frame != frame { panel.frame = frame }
    }

    // MARK: - 動き

    private enum Placement {
        case rest
        case hold(CGFloat)
        case slide(open: Bool, SidebarSwipeMotion)
    }

    /// 見せる直前の中身に揃える。動きの開始時刻を決める前に呼ぶ。
    func prepareToShow() {
        guard isParked else { return }
        if model.isPrepared && store.activeLibrarySection == .history {
            // 用意した履歴は画面の外に置いたまま動かし始める。先に配置を変えると、
            // 溜まった画面の更新がその場で走り、動き出しが遅れる。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.drawer.isActive else { return }
                self.unpark()
            }
            return
        }
        model.isPrepared = false
        unpark()
        panel.needsLayout = true
        panel.layoutSubtreeIfNeeded()
    }

    /// 見えている位置を変えずに、押した先やスワイプの判定に使う配置を画面の中へ移す。
    private func unpark() {
        guard isParked else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isParked = false
        placeViews()
        place()
        CATransaction.commit()
    }

    func hold(openness: CGFloat) {
        placement = .hold(openness)
        place()
    }

    func slide(open: Bool, motion: SidebarSwipeMotion) {
        placement = .slide(open: open, motion)
        place()
    }

    func rest(open: Bool) {
        placement = .rest
        isParked = !open
        placeViews()
        dim.alphaValue = open ? LibraryDrawerAnimation.dimming : 0
        place()
        if open, model.usesCachedIconsOnly { model.usesCachedIconsOnly = false }
    }

    private func place() {
        guard let panelLayer = panel.layer, let dimLayer = dim.layer else { return }
        let dimming = LibraryDrawerAnimation.dimming
        let origin = isParked ? Self.hostWidth : 0
        func x(_ openness: CGFloat) -> CGFloat { origin + (openness - 1) * travel }
        switch placement {
        case .rest:
            panelLayer.removeAnimation(forKey: Self.slideKey)
            dimLayer.removeAnimation(forKey: Self.slideKey)
        case .hold(let openness):
            let scale = window?.backingScaleFactor ?? 2
            panelLayer.add(Self.still("transform.translation.x", at: (x(openness) * scale).rounded() / scale), forKey: Self.slideKey)
            dimLayer.add(Self.still("opacity", at: dimming * openness), forKey: Self.slideKey)
        case .slide(let open, let motion):
            let rest: CGFloat = open ? 1 : 0
            panelLayer.add(motion.animation(
                "transform.translation.x", from: x(rest + motion.start), to: x(rest), on: panelLayer
            ), forKey: Self.slideKey)
            dimLayer.add(motion.animation(
                "opacity", from: (rest + motion.start) * dimming, to: rest * dimming, on: dimLayer
            ), forKey: Self.slideKey)
        }
    }

    private static func still(_ keyPath: String, at value: CGFloat) -> CABasicAnimation {
        let still = CABasicAnimation(keyPath: keyPath)
        still.fromValue = value
        still.toValue = value
        still.duration = 3600
        still.fillMode = .both
        still.isRemovedOnCompletion = false
        return still
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 閉じ始めたら、すぐ下のサイドバーやページを操作できる。
        guard store.isHistoryDrawerPresented, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        guard local.x < LibraryDrawerAnimation.width(of: store.activeLibrarySection) else { return dim }
        return panel.hitTest(local) ?? panel
    }
}

/// パネルの外側。押すと閉じる。
private final class LibraryDrawerDimView: NSView {
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
