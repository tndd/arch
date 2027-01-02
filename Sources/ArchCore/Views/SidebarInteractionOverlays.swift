import AppKit
import SwiftUI

// MARK: - Two-Finger Horizontal Swipe Tracker for Sidebar & Drawer (#89, #159)

/// トラックパッド 2 本指横スワイプのリアルタイム状態イベント (#159)。
public enum SidebarSpaceSwipeEvent: Equatable, Sendable {
    /// ドラッグ中の正規化進捗（`-1.0...1.0`。負＝次スペース／左へ押し戻し、正＝前スペース／右へ引き出し。端ではラバーバンド減衰）。
    case changed(progress: CGFloat)
    /// 指を離したときの確定結果（`+1` 次スペース／左スワイプ確定、`-1` 前スペース／右スワイプ確定、`0` 元へ復帰）と、
    /// その時の速さ（ページ幅/秒、右向きが正）。
    case ended(targetOffset: Int, velocity: CGFloat = 0)
    /// ジェスチャーがキャンセルされた（元へ復帰）。
    case cancelled
}

/// サイドバーのスペース切替・左端右スワイプ履歴展開・履歴ドロワーの左スワイプ閉じで
/// 共通利用する純 Swift 横スワイプ状態マシン。縦スクロール・慣性フェーズを確実に分離する。
public struct HorizontalTrackpadSwipeTracker: Sendable {
    public let horizontalThreshold: CGFloat
    public let dominanceRatio: CGFloat
    public let commitProgressThreshold: CGFloat

    private enum AxisLock: Sendable {
        case undecided
        case horizontal
        case vertical
    }

    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    /// 離した時の速さを求めるための、直前の動き。
    private var samples: [(time: TimeInterval, deltaX: CGFloat)] = []
    /// 動いている途中で触れた時の、指を置いた時点の位置（端での減衰をかける前の値）。
    private var origin: CGFloat = 0
    private var didTriggerInGesture: Bool = false
    private var axisLock: AxisLock = .undecided
    private var absorbHorizontalMomentum: Bool = false

    /// 現在水平スワイプをロックして進行中かどうか（エリア外イベントでの不要な `.cancelled` 発火を防ぐ）。
    public var isHorizontalActive: Bool {
        axisLock == .horizontal
    }

    public init(
        horizontalThreshold: CGFloat = 42,
        dominanceRatio: CGFloat = 1.35,
        commitProgressThreshold: CGFloat = 0.28
    ) {
        self.horizontalThreshold = horizontalThreshold
        self.dominanceRatio = dominanceRatio
        self.commitProgressThreshold = commitProgressThreshold
    }

    public mutating func reset() {
        accumulatedX = 0
        accumulatedY = 0
        samples.removeAll()
        origin = 0
        didTriggerInGesture = false
        axisLock = .undecided
    }

    /// リアルタイム指追従スワイプ用のイベント処理 (#159)。
    /// `shouldConsumeEvent` が true のとき、横スワイプが縦スクロールと干渉しないよう AppKit 側でイベントを消費する。
    public mutating func consumeInteractive(
        deltaX: CGFloat,
        deltaY: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        hasPreciseDeltas: Bool,
        canSwipePrev: Bool,
        canSwipeNext: Bool,
        pageWidth: CGFloat,
        timestamp: TimeInterval = 0,
        prevLimit: CGFloat = 1,
        currentProgress: () -> CGFloat = { 0 }
    ) -> (event: SidebarSpaceSwipeEvent?, shouldConsumeEvent: Bool) {
        guard hasPreciseDeltas else { return (nil, false) }

        // 指を離した後の慣性スクロールでは絶対に切替を発火させない。
        // ただし直前が水平スワイプだった場合、横方向の慣性イベントは静かに消費して縦ブレを防ぐ。
        if !momentumPhase.isEmpty {
            if momentumPhase == .ended || momentumPhase == .cancelled {
                let wasAbsorbing = absorbHorizontalMomentum
                absorbHorizontalMomentum = false
                return (nil, wasAbsorbing)
            }
            return (nil, absorbHorizontalMomentum)
        }

        if phase == .began || phase == .mayBegin {
            reset()
            absorbHorizontalMomentum = false
        }

        if phase == .cancelled {
            let wasHorizontal = (axisLock == .horizontal)
            reset()
            absorbHorizontalMomentum = false
            return (wasHorizontal ? .cancelled : nil, wasHorizontal)
        }

        if phase == .ended {
            let wasHorizontal = (axisLock == .horizontal)
            guard wasHorizontal else {
                reset()
                return (nil, false)
            }
            let width = max(120, pageWidth)
            let progress = Self.clampedProgress(
                raw: origin + accumulatedX / width,
                canSwipePrev: canSwipePrev,
                canSwipeNext: canSwipeNext,
                prevLimit: prevLimit
            )
            let velocity = releaseVelocity(at: timestamp)
            // 弾いた時は向きで、ゆっくり離した時は位置で決める。
            let direction: CGFloat
            if abs(velocity) >= Self.flickSpeed {
                direction = velocity * accumulatedX > 0 || velocity * progress > 0 ? velocity : 0
            } else {
                direction = abs(progress) >= commitProgressThreshold ? progress : 0
            }
            let targetOffset = direction < 0 && canSwipeNext ? 1 : (direction > 0 && canSwipePrev ? -1 : 0)
            reset()
            absorbHorizontalMomentum = true
            return (.ended(targetOffset: targetOffset, velocity: velocity / width), true)
        }

        // ジェスチャー中（.began / .changed）
        accumulatedX += deltaX
        accumulatedY += deltaY
        samples.append((timestamp, deltaX))
        samples.removeAll { timestamp - $0.time > Self.velocityWindow }

        if axisLock == .undecided {
            let absX = abs(accumulatedX)
            let absY = abs(accumulatedY)
            if absX >= 6 && absX > absY * dominanceRatio {
                axisLock = .horizontal
                origin = Self.rawProgress(
                    forClamped: currentProgress(), canSwipePrev: canSwipePrev, canSwipeNext: canSwipeNext
                )
            } else if absY >= 6 && absY >= absX {
                axisLock = .vertical
                return (nil, false)
            } else {
                return (nil, false)
            }
        }

        guard axisLock == .horizontal else {
            return (nil, false)
        }

        let progress = Self.clampedProgress(
            raw: origin + accumulatedX / max(120, pageWidth),
            canSwipePrev: canSwipePrev,
            canSwipeNext: canSwipeNext,
            prevLimit: prevLimit
        )
        return (.changed(progress: progress), true)
    }

    /// 端のスペースでそれ以上進めない方向へ引いたときに滑らかなラバーバンド抵抗をかける。
    public static func clampedProgress(
        raw: CGFloat, canSwipePrev: Bool, canSwipeNext: Bool, prevLimit: CGFloat = 1
    ) -> CGFloat {
        if raw < 0 && !canSwipeNext {
            return -0.22 * (1 - exp(-abs(raw) * 2.4))
        }
        if raw > 0 && !canSwipePrev {
            return 0.22 * (1 - exp(-abs(raw) * 2.4))
        }
        return min(prevLimit, max(-1.0, raw))
    }

    /// `clampedProgress` の逆算。戻っている途中の端の一覧を、見えている位置から引き直すために使う。
    private static func rawProgress(forClamped progress: CGFloat, canSwipePrev: Bool, canSwipeNext: Bool) -> CGFloat {
        guard progress != 0, progress < 0 ? !canSwipeNext : !canSwipePrev else { return progress }
        let raw = -log(1 - min(abs(progress) / 0.22, 0.95)) / 2.4
        return progress < 0 ? -raw : raw
    }

    /// これより速く弾けば、短い距離でも切り替える（pt/秒）。
    private static let flickSpeed: CGFloat = 300
    private static let velocityWindow: TimeInterval = 0.08

    private func releaseVelocity(at time: TimeInterval) -> CGFloat {
        let recent = samples.filter { time - $0.time <= Self.velocityWindow }
        guard let first = recent.first, time > first.time else { return 0 }
        // 最初の動きは、その時刻より前に起きている。
        return recent.dropFirst().reduce(0) { $0 + $1.deltaX } / CGFloat(time - first.time)
    }

    /// Consumes one trackpad scroll event sample and returns `+1` (next Space), `-1` (previous Space),
    /// or `nil` when no Space switch should occur.
    public mutating func consume(
        deltaX: CGFloat,
        deltaY: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        hasPreciseDeltas: Bool
    ) -> Int? {
        guard hasPreciseDeltas else { return nil }
        // Never trigger on inertial momentum after fingers lift.
        if !momentumPhase.isEmpty {
            return nil
        }

        if phase == .began || phase == .mayBegin {
            reset()
        }

        if phase == .ended || phase == .cancelled {
            reset()
            return nil
        }

        guard !didTriggerInGesture else { return nil }

        accumulatedX += deltaX
        accumulatedY += deltaY

        let absX = abs(accumulatedX)
        let absY = abs(accumulatedY)
        guard absX >= horizontalThreshold, absX > absY * dominanceRatio else {
            return nil
        }

        didTriggerInGesture = true
        // macOS `scrollingDeltaX < 0` scrolls content right (next Space: +1); `> 0` scrolls left (previous Space: -1).
        return accumulatedX < 0 ? 1 : -1
    }
}

/// 後方互換用の型エイリアス。
public typealias SidebarSpaceSwipeTracker = HorizontalTrackpadSwipeTracker

// MARK: - Sidebar Coordinate Host NSView (Top-Left Flipped Coordinates Matching SwiftUI)

internal struct SidebarDragHostRepresentable: NSViewRepresentable {
    let dragSession: SidebarDragSession
    let canSwipePrev: Bool
    let canSwipeNext: Bool
    var canPullLeadingDrawer: Bool = false
    var isSwipeSuspendedProvider: (() -> Bool)? = nil
    /// 引き出すパネルの移動距離。サイドバーの幅を超えても指に追従させる。
    var leadingDrawerTravel: CGFloat = 0
    var swipeOrigin: () -> CGFloat = { 0 }
    let onInteractiveSwipe: @MainActor (SidebarSpaceSwipeEvent) -> Void

    func makeNSView(context: Context) -> SidebarDragHostNSView {
        let view = SidebarDragHostNSView()
        dragSession.dragHostView = view
        view.dragSession = dragSession
        view.canSwipePrev = canSwipePrev
        view.canSwipeNext = canSwipeNext
        view.canPullLeadingDrawer = canPullLeadingDrawer
        view.isSwipeSuspendedProvider = isSwipeSuspendedProvider
        view.leadingDrawerTravel = leadingDrawerTravel
        view.swipeOrigin = swipeOrigin
        view.onInteractiveSwipe = onInteractiveSwipe
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostNSView, context: Context) {
        dragSession.dragHostView = nsView
        nsView.dragSession = dragSession
        nsView.canSwipePrev = canSwipePrev
        nsView.canSwipeNext = canSwipeNext
        nsView.canPullLeadingDrawer = canPullLeadingDrawer
        nsView.isSwipeSuspendedProvider = isSwipeSuspendedProvider
        nsView.leadingDrawerTravel = leadingDrawerTravel
        nsView.swipeOrigin = swipeOrigin
        nsView.onInteractiveSwipe = onInteractiveSwipe
        nsView.installSwipeMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: SidebarDragHostNSView, coordinator: ()) {
        nsView.removeSwipeMonitor()
    }
}

internal final class SidebarDragHostNSView: NSView {
    override var isFlipped: Bool { true }

    weak var dragSession: SidebarDragSession?
    var canSwipePrev: Bool = false
    var canSwipeNext: Bool = false
    var canPullLeadingDrawer: Bool = false
    var leadingDrawerTravel: CGFloat = 0
    var isSwipeSuspendedProvider: (() -> Bool)?
    var swipeOrigin: () -> CGFloat = { 0 }
    var onInteractiveSwipe: (@MainActor (SidebarSpaceSwipeEvent) -> Void)?

    private var swipeTracker = HorizontalTrackpadSwipeTracker()
    nonisolated(unsafe) private var scrollMonitor: Any?

    private var canSwipeHorizontally: Bool {
        canSwipePrev || canSwipeNext || canPullLeadingDrawer
    }

    deinit {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installSwipeMonitorIfNeeded()
        } else {
            removeSwipeMonitor()
        }
    }

    func installSwipeMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  self.canSwipeHorizontally,
                  self.dragSession?.isDragging != true,
                  let window = self.window,
                  event.window === window,
                  window.attachedSheet == nil,
                  !ThemedContextMenuPresenter.shared.isPresented,
                  !(self.isSwipeSuspendedProvider?() ?? false),
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPoint) else {
                // 実際に水平スワイプ中だった場合のみキャンセル通知し、Web ページ側スクロール終了ごとの無駄な発火を防ぐ
                if (event.phase == .ended || event.phase == .cancelled), self.swipeTracker.isHorizontalActive {
                    self.swipeTracker.reset()
                    self.onInteractiveSwipe?(.cancelled)
                }
                return event
            }
            let pageWidth = max(160, self.bounds.width)
            let result = self.swipeTracker.consumeInteractive(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                canSwipePrev: self.canSwipePrev || self.canPullLeadingDrawer,
                canSwipeNext: self.canSwipeNext,
                pageWidth: pageWidth,
                timestamp: event.timestamp,
                prevLimit: self.canPullLeadingDrawer ? max(1, self.leadingDrawerTravel / pageWidth) : 1,
                currentProgress: self.swipeOrigin
            )
            if let swipeEvent = result.event {
                self.onInteractiveSwipe?(swipeEvent)
            }
            return result.shouldConsumeEvent ? nil : event
        }
    }

    func removeSwipeMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        swipeTracker.reset()
    }

    func findSidebarScrollView() -> NSScrollView? {
        dragSession?.pageView?.enclosingScrollView
    }
}

// MARK: - Library Drawer Left-Swipe Dismiss Host

/// 履歴／ライブラリドロワー上で 2 本指左スワイプを検出し、縦スクロールを妨げずに
/// リアルタイム指追従で元のサイドバーへ戻すための軽量 AppKit モニター。
internal struct LibraryDrawerSwipeHostRepresentable: NSViewRepresentable {
    var isSuspendedProvider: (() -> Bool)? = nil
    var swipeOrigin: () -> CGFloat = { 0 }
    let onInteractiveSwipe: @MainActor (SidebarSpaceSwipeEvent) -> Void

    func makeNSView(context: Context) -> LibraryDrawerSwipeHostNSView {
        let view = LibraryDrawerSwipeHostNSView()
        view.isSuspendedProvider = isSuspendedProvider
        view.swipeOrigin = swipeOrigin
        view.onInteractiveSwipe = onInteractiveSwipe
        return view
    }

    func updateNSView(_ nsView: LibraryDrawerSwipeHostNSView, context: Context) {
        nsView.isSuspendedProvider = isSuspendedProvider
        nsView.swipeOrigin = swipeOrigin
        nsView.onInteractiveSwipe = onInteractiveSwipe
        nsView.installSwipeMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: LibraryDrawerSwipeHostNSView, coordinator: ()) {
        nsView.removeSwipeMonitor()
    }
}

internal final class LibraryDrawerSwipeHostNSView: NSView {
    override var isFlipped: Bool { true }

    var isSuspendedProvider: (() -> Bool)?
    var swipeOrigin: () -> CGFloat = { 0 }
    var onInteractiveSwipe: (@MainActor (SidebarSpaceSwipeEvent) -> Void)?

    private var swipeTracker = HorizontalTrackpadSwipeTracker(
        horizontalThreshold: 36,
        dominanceRatio: 1.4,
        commitProgressThreshold: 0.12
    )
    nonisolated(unsafe) private var scrollMonitor: Any?

    deinit {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installSwipeMonitorIfNeeded()
        } else {
            removeSwipeMonitor()
        }
    }

    func installSwipeMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  window.attachedSheet == nil,
                  !ThemedContextMenuPresenter.shared.isPresented,
                  !(self.isSuspendedProvider?() ?? false),
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPoint) else {
                if (event.phase == .ended || event.phase == .cancelled), self.swipeTracker.isHorizontalActive {
                    self.swipeTracker.reset()
                    self.onInteractiveSwipe?(.cancelled)
                }
                return event
            }
            // ドロワー上では左方向スワイプ（deltaX < 0 → progress < 0）のみを閉じ動作として受け付ける
            let result = self.swipeTracker.consumeInteractive(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                canSwipePrev: false,
                canSwipeNext: true,
                // パネルの端を、指と同じ距離だけ動かす。
                pageWidth: self.bounds.width + LibraryDrawerAnimation.shadowWidth,
                timestamp: event.timestamp,
                currentProgress: self.swipeOrigin
            )
            if let swipeEvent = result.event {
                self.onInteractiveSwipe?(swipeEvent)
            }
            return result.shouldConsumeEvent ? nil : event
        }
    }

    func removeSwipeMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        swipeTracker.reset()
    }
}

// MARK: - AppKit Click + Double-Click + Shift/Cmd-Click + Live Drag Trigger Overlay

internal struct SidebarItemInteractionOverlay: NSViewRepresentable {
    let dragSession: SidebarDragSession
    var feedback: TabFeedback? = nil
    /// タブの行とタイルで入れる。演出と並べ替えの動きが、位置を調べるのに使う。
    var tabID: UUID? = nil
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onStartDrag: @MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.dragSession = dragSession
        view.feedback = feedback
        view.tabID = tabID
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onStartDrag = onStartDrag
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.dragSession = dragSession
        nsView.feedback = feedback
        nsView.tabID = tabID
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onStartDrag = onStartDrag
    }
}

internal final class SidebarItemInteractionNSView: NSView {
    weak var dragSession: SidebarDragSession?
    weak var feedback: TabFeedback?
    var tabID: UUID?
    var onClick: (@MainActor (NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    var onStartDrag: (@MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool)?

    private var mouseDownPoint: NSPoint?
    private var mouseDownModifiers: NSEvent.ModifierFlags = []
    private var didStartDrag: Bool = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            mouseDownPoint = nil
            didStartDrag = false
            feedback?.end(click: false)
            super.rightMouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        mouseDownPoint = point
        let y = point.y / max(bounds.height, 1)
        feedback?.begin(at: UnitPoint(x: point.x / max(bounds.width, 1), y: isFlipped ? y : 1 - y), on: self)
        mouseDownModifiers = event.modifierFlags
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4.0 else { return }

        guard let host = dragSession?.dragHostView, host.window != nil else { return }
        let itemRectInWindow = convert(bounds, to: nil)
        let itemRectInSidebar = host.convert(itemRectInWindow, from: nil)
        let cursorInSidebar = host.convert(event.locationInWindow, from: nil)

        if onStartDrag?(itemRectInSidebar, cursorInSidebar) == true {
            feedback?.end(click: false)
            didStartDrag = true
            mouseDownPoint = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = didStartDrag
        let hadDown = (mouseDownPoint != nil)
        let modifiers = mouseDownModifiers.union(event.modifierFlags)
        mouseDownPoint = nil
        didStartDrag = false

        if hadDown && !wasDrag {
            let flags = modifiers.intersection(.deviceIndependentFlagsMask)
            if event.clickCount == 2,
               !flags.contains(.shift),
               !flags.contains(.command),
               let onDoubleClick {
                feedback?.end(click: false)
                onDoubleClick()
            } else {
                feedback?.end(click: true)
                onClick?(modifiers)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
        feedback?.end(click: false)
        super.rightMouseDown(with: event)
    }
}

internal struct SidebarThemePalette {
    let isDarkTheme: Bool
    let primaryText: Color
    let secondaryText: Color
    let surfaceFill: Color
    let activeSurfaceFill: Color

    init(isDarkTheme: Bool) {
        self.isDarkTheme = isDarkTheme
        self.primaryText = isDarkTheme ? .white.opacity(0.92) : .black.opacity(0.88)
        self.secondaryText = isDarkTheme ? .white.opacity(0.56) : .black.opacity(0.54)
        self.surfaceFill = isDarkTheme ? .white.opacity(0.09) : .black.opacity(0.065)
        self.activeSurfaceFill = isDarkTheme ? .white.opacity(0.20) : .white.opacity(0.75)
    }
}
