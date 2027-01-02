import AppKit
import SwiftUI

/// スペースごとの本物の一覧を並べ、レイヤーだけを動かして切り替える土台 (#200)。
///
/// 左右の一覧は静止中に作って描いておく。切り替えでは行を作り直さず、選択中の一覧が入れ替わるだけになる。
internal struct SidebarSpacePager: NSViewRepresentable {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let swipe: SidebarSwipeState
    let spaceIDs: [UUID]

    func makeNSView(context: Context) -> SidebarSpacePagerNSView {
        SidebarSpacePagerNSView(store: store, dragSession: dragSession, swipe: swipe)
    }

    func updateNSView(_ nsView: SidebarSpacePagerNSView, context: Context) {
        nsView.update(spaceIDs: spaceIDs)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarSpacePagerNSView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

internal final class SidebarSpacePagerNSView: NSView, SidebarSwipeFollower {
    /// 押した時の波紋が行の外へ広がる分。
    static let halo: CGFloat = 7
    /// 閉じた行の演出が、縮んだ一覧の下で切れないように広げる分。
    private static let effectRoom: CGFloat = 2000
    /// 一度作った一覧を残しておく上限。
    private static let maxPages = 5

    private let store: BrowserStore
    private let dragSession: SidebarDragSession
    private let clip = SidebarPagerClipView()
    private let stage: DelightStageView
    private var pages: [UUID: SidebarPageHostingView] = [:]
    private var spaceIDs: [UUID] = []
    private(set) var activeID: UUID
    /// 隣り合わないスペースへ直接移った時の、移動元の位置。
    private var outgoing: (id: UUID, slot: CGFloat)?
    private var isMoving = false
    private var prepareWork: DispatchWorkItem?

    init(store: BrowserStore, dragSession: SidebarDragSession, swipe: SidebarSwipeState) {
        self.store = store
        self.dragSession = dragSession
        stage = DelightStageView(store: store)
        activeID = store.activeSpaceID
        spaceIDs = store.activeSpaces.map(\.id)
        super.init(frame: .zero)
        wantsLayer = true
        clip.clipsToBounds = true
        addSubview(clip)
        clip.addSubview(stage)
        swipe.add(self)
        showOnlyActive()
        observeSpaces()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let shown = pages.values.filter { !$0.isHidden }
        let height = shown.map { $0.intrinsicContentSize.height - Self.halo * 2 }.max() ?? 0
        return NSSize(width: pageWidth, height: max(0, height))
    }

    private var pageWidth: CGFloat { max(120, store.sidebarWidth - 16) }
    /// 隣の一覧が波紋の余白に覗かないよう、サイドバーの幅だけ離す。指の動きとも 1 対 1 になる。
    private var stride: CGFloat { pageWidth + 16 }

    func page(for spaceID: UUID) -> SidebarPageHostingView? { pages[spaceID] }

    func update(spaceIDs newIDs: [UUID]) {
        guard newIDs != spaceIDs else { return }
        spaceIDs = newIDs
        let existing = Set(store.spaces.map(\.id))
        for id in pages.keys where !existing.contains(id) && id != activeID { remove(id) }
        schedulePrepare()
    }

    override func layout() {
        super.layout()
        layoutPages()
    }

    private func layoutPages() {
        let halo = Self.halo
        var height: CGFloat = 0
        for page in pages.values {
            let size = page.intrinsicContentSize
            let frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
            if page.frame != frame { page.frame = frame }
            height = max(height, size.height)
        }
        // 背の高い隣の一覧も切れないよう、縦は全ページ分を見せる。
        let frame = NSRect(x: -halo, y: -halo, width: pageWidth + halo * 2, height: height + Self.effectRoom)
        if clip.frame != frame { clip.frame = frame }
        if stage.frame != clip.bounds { stage.frame = clip.bounds }
    }

    // MARK: - 一覧の用意

    @discardableResult
    private func makePage(for spaceID: UUID) -> SidebarPageHostingView? {
        if let page = pages[spaceID] { return page }
        guard let space = store.spaces.first(where: { $0.id == spaceID }) else { return nil }
        let page = SidebarPageHostingView(store: store, dragSession: dragSession, model: SidebarPageModel(space: space))
        page.onSizeChange = { [weak self] in
            self?.needsLayout = true
            self?.invalidateIntrinsicContentSize()
        }
        page.isHidden = true
        pages[spaceID] = page
        clip.addSubview(page, positioned: .below, relativeTo: stage)
        return page
    }

    private func remove(_ spaceID: UUID) {
        pages.removeValue(forKey: spaceID)?.removeFromSuperview()
    }

    private func observeSpaces() {
        withObservationTracking {
            _ = store.spaces
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeSpaces()
                self?.schedulePrepare()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { prepareWork?.cancel() } else { schedulePrepare() }
    }

    private func schedulePrepare(postponed: Int = 0) {
        prepareWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.prepareNeighbors(postponed: postponed) }
        prepareWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// 手が止まっている間に、左右の一覧を 1 つずつ作って描いておく。
    private func prepareNeighbors(postponed: Int) {
        guard window != nil, !isMoving, !dragSession.isDragging else { return }
        if Self.inputIsRecent, postponed < 10 { return schedulePrepare(postponed: postponed + 1) }
        guard let index = spaceIDs.firstIndex(of: activeID) else { return }
        for id in [index + 1, index - 1].filter(spaceIDs.indices.contains).map({ spaceIDs[$0] }) {
            let isNew = pages[id] == nil
            guard let page = makePage(for: id) else { continue }
            if page.model.refresh(from: store) || isNew { drawAhead(page) }
            if isNew { return schedulePrepare(postponed: postponed) }
        }
        let far = pages.keys.sorted { distance($0, from: index) > distance($1, from: index) }
        for id in far.prefix(max(0, pages.count - Self.maxPages)) where id != activeID { remove(id) }
    }

    private func distance(_ spaceID: UUID, from index: Int) -> Int {
        spaceIDs.firstIndex(of: spaceID).map { abs($0 - index) } ?? .max
    }

    private static var inputIsRecent: Bool {
        [CGEventType.keyDown, .scrollWheel, .leftMouseDragged].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 0.5
        }
    }

    /// 透明のまま一度描き、最初のスワイプでは見せるだけにする。
    private func drawAhead(_ page: SidebarPageHostingView) {
        page.alphaValue = 0
        page.isHidden = false
        layoutPages()
        page.layoutSubtreeIfNeeded()
        page.displayIfNeeded()
        page.isHidden = true
        page.alphaValue = 1
    }

    // MARK: - 動き

    private func slot(of spaceID: UUID) -> CGFloat {
        if let outgoing, outgoing.id == spaceID { return outgoing.slot }
        guard let index = spaceIDs.firstIndex(of: spaceID), let active = spaceIDs.firstIndex(of: activeID) else { return 0 }
        return CGFloat(index - active)
    }

    func prepareSwipe(to spaceID: UUID) {
        guard let page = makePage(for: spaceID) else { return }
        page.model.refresh(from: store)
        layoutPages()
        page.layoutSubtreeIfNeeded()
    }

    func followSwipe(progress: CGFloat, toward spaceID: UUID?) {
        if !isMoving { stage.clear() }
        isMoving = true
        prepareWork?.cancel()
        outgoing = nil
        for (id, page) in pages {
            let isShown = id == activeID || id == spaceID
            setHidden(page, !isShown)
            if isShown { page.hold(at: (slot(of: id) + progress) * stride) }
        }
    }

    func landSwipe(on spaceID: UUID, motion: SidebarSwipeMotion) {
        isMoving = true
        prepareWork?.cancel()
        let previous = activeID
        activeID = spaceID
        if previous != spaceID { stage.clear() }
        outgoing = previous == spaceID ? outgoing : (previous, motion.start > 0 ? -1 : 1)
        makePage(for: spaceID)
        for (id, page) in pages where id == spaceID || !page.isHidden {
            setHidden(page, false)
            page.slide(from: slot(of: id) * stride, distance: stride, motion: motion)
        }
        useActivePageForDragging()
    }

    func restSwipe(on spaceID: UUID) {
        activeID = spaceID
        showOnlyActive()
        schedulePrepare()
    }

    private func showOnlyActive() {
        isMoving = false
        outgoing = nil
        let active = makePage(for: activeID)
        stage.page = active
        for page in pages.values {
            page.stopMoving()
            setHidden(page, page !== active)
        }
        useActivePageForDragging()
    }

    private func setHidden(_ page: NSView, _ hidden: Bool) {
        guard page.isHidden != hidden else { return }
        page.isHidden = hidden
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    private func useActivePageForDragging() {
        guard let page = pages[activeID] else { return }
        dragSession.pageView = page
        dragSession.sections = page.model.sections
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 着地の途中でも、押した先は移動先の一覧にする。
        guard let page = pages[activeID], let superview else { return nil }
        let local = page.convert(point, from: superview)
        guard page.bounds.insetBy(dx: Self.halo, dy: Self.halo).contains(local) else { return nil }
        return page.hitTest(clip.convert(point, from: superview))
    }
}

private final class SidebarPagerClipView: NSView {
    override var isFlipped: Bool { true }
}

/// 1 スペース分の一覧。位置はレイヤーの横移動だけで決め、行の配置はやり直さない。
internal final class SidebarPageHostingView: NSHostingView<SidebarSpacePageView> {
    private static let slideKey = "sidebarSlide"
    let model: SidebarPageModel
    var onSizeChange: (() -> Void)?
    private let store: BrowserStore
    private let dragSession: SidebarDragSession
    private var rowState: SidebarRowState

    init(store: BrowserStore, dragSession: SidebarDragSession, model: SidebarPageModel) {
        self.model = model
        self.store = store
        self.dragSession = dragSession
        rowState = model.rowState(in: store)
        super.init(rootView: SidebarSpacePageView(store: store, dragSession: dragSession, model: model))
        sizingOptions = [.intrinsicContentSize]
        safeAreaRegions = []
        wantsLayer = true
    }

    @available(*, unavailable)
    required init(rootView: SidebarSpacePageView) { fatalError("init(rootView:) is not supported") }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }

    override func layout() {
        let old = rowState
        rowState = model.rowState(in: store)
        if dragSession.isDragging { rowState.dropTarget = dragSession.previewTarget }
        guard rowState != old else { return super.layout() }
        // グリッドとの出入りは一覧の外の高さも変わるので、SwiftUI の動きに任せる。
        let reorders = old.dropTarget?.isGrid == false && rowState.dropTarget?.isGrid == false
        let animates = window != nil && !isHiddenOrHasHiddenAncestor && (reorders || !dragSession.isDragging)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let slide = animates ? SidebarRowSlide(page: self) : nil
        super.layout()
        slide?.run(in: self, from: old, to: rowState)
    }

    func hold(at x: CGFloat) {
        guard let layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        let x = (x * scale).rounded() / scale
        let still = CABasicAnimation(keyPath: "transform.translation.x")
        still.fromValue = x
        still.toValue = x
        still.duration = 3600
        still.fillMode = .both
        still.isRemovedOnCompletion = false
        layer.add(still, forKey: Self.slideKey)
    }

    func slide(from rest: CGFloat, distance: CGFloat, motion: SidebarSwipeMotion) {
        guard let layer else { return }
        layer.add(motion.animation(
            "transform.translation.x", from: rest + motion.start * distance, to: rest, on: layer
        ), forKey: Self.slideKey)
    }

    func stopMoving() {
        layer?.removeAnimation(forKey: Self.slideKey)
    }
}
