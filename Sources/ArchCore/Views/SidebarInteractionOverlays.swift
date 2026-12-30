import AppKit
import SwiftUI

// MARK: - Two-Finger Horizontal Swipe Tracker for Sidebar Space Switching (#89, #159)

/// サイドバー 2 本指横スワイプのリアルタイム状態イベント (#159)。
public enum SidebarSpaceSwipeEvent: Equatable, Sendable {
    /// ドラッグ中の正規化進捗（`-1.0...1.0`。負＝次スペース方向、正＝前スペース方向。端ではラバーバンド減衰）。
    case changed(progress: CGFloat)
    /// 指を離したときの確定結果（`+1` 次スペース / `-1` 前スペース / `0` 元のスペースへ復帰）。
    case ended(targetOffset: Int)
    /// ジェスチャーがキャンセルされた（元のスペースへ復帰）。
    case cancelled
}

/// Pure state machine classifying trackpad two-finger scroll deltas on the sidebar into
/// real-time interactive Space swipe progress (`-1...1`) or single-shot Space switch offsets
/// (`+1` next Space / `-1` previous Space), ignoring vertical scrolling and post-release momentum phases.
public struct SidebarSpaceSwipeTracker: Sendable {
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
    private var lastDeltaX: CGFloat = 0
    private var didTriggerInGesture: Bool = false
    private var axisLock: AxisLock = .undecided
    private var absorbHorizontalMomentum: Bool = false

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
        lastDeltaX = 0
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
        pageWidth: CGFloat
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
            let rawProgress = accumulatedX / max(120, pageWidth)
            let progress = Self.clampedProgress(
                raw: rawProgress,
                canSwipePrev: canSwipePrev,
                canSwipeNext: canSwipeNext
            )
            let targetOffset: Int
            if canSwipeNext && (progress <= -commitProgressThreshold || (lastDeltaX <= -8 && rawProgress < -0.06)) {
                targetOffset = 1
            } else if canSwipePrev && (progress >= commitProgressThreshold || (lastDeltaX >= 8 && rawProgress > 0.06)) {
                targetOffset = -1
            } else {
                targetOffset = 0
            }
            reset()
            absorbHorizontalMomentum = true
            return (.ended(targetOffset: targetOffset), true)
        }

        // ジェスチャー中（.began / .changed）
        accumulatedX += deltaX
        accumulatedY += deltaY
        if deltaX != 0 {
            lastDeltaX = deltaX
        }

        if axisLock == .undecided {
            let absX = abs(accumulatedX)
            let absY = abs(accumulatedY)
            if absX >= 6 && absX > absY * dominanceRatio {
                axisLock = .horizontal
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

        let rawProgress = accumulatedX / max(120, pageWidth)
        let progress = Self.clampedProgress(
            raw: rawProgress,
            canSwipePrev: canSwipePrev,
            canSwipeNext: canSwipeNext
        )
        return (.changed(progress: progress), true)
    }

    /// 端のスペースでそれ以上進めない方向へ引いたときに滑らかなラバーバンド抵抗をかける。
    public static func clampedProgress(raw: CGFloat, canSwipePrev: Bool, canSwipeNext: Bool) -> CGFloat {
        if raw < 0 && !canSwipeNext {
            return -0.22 * (1 - exp(-abs(raw) * 2.4))
        }
        if raw > 0 && !canSwipePrev {
            return 0.22 * (1 - exp(-abs(raw) * 2.4))
        }
        return min(1.0, max(-1.0, raw))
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

// MARK: - Sidebar Coordinate Host NSView (Top-Left Flipped Coordinates Matching SwiftUI)

internal struct SidebarDragHostRepresentable: NSViewRepresentable {
    let dragSession: SidebarDragSession
    let canSwipePrev: Bool
    let canSwipeNext: Bool
    let onInteractiveSwipe: @MainActor (SidebarSpaceSwipeEvent) -> Void

    func makeNSView(context: Context) -> SidebarDragHostNSView {
        let view = SidebarDragHostNSView()
        dragSession.dragHostView = view
        view.dragSession = dragSession
        view.canSwipePrev = canSwipePrev
        view.canSwipeNext = canSwipeNext
        view.onInteractiveSwipe = onInteractiveSwipe
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostNSView, context: Context) {
        dragSession.dragHostView = nsView
        nsView.dragSession = dragSession
        nsView.canSwipePrev = canSwipePrev
        nsView.canSwipeNext = canSwipeNext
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
    var onInteractiveSwipe: (@MainActor (SidebarSpaceSwipeEvent) -> Void)?

    private var swipeTracker = SidebarSpaceSwipeTracker()
    nonisolated(unsafe) private var scrollMonitor: Any?

    private var canSwipeSpaces: Bool {
        canSwipePrev || canSwipeNext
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
                  self.canSwipeSpaces,
                  self.dragSession?.isDragging != true,
                  let window = self.window,
                  event.window === window,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPoint) else {
                if event.phase == .ended || event.phase == .cancelled {
                    self.swipeTracker.reset()
                    self.onInteractiveSwipe?(.cancelled)
                }
                return event
            }
            let result = self.swipeTracker.consumeInteractive(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                canSwipePrev: self.canSwipePrev,
                canSwipeNext: self.canSwipeNext,
                pageWidth: max(160, self.bounds.width)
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
        guard let root = superview else { return nil }
        return Self.findScrollView(in: root)
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView {
            return sv
        }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) {
                return found
            }
        }
        return nil
    }
}

// MARK: - AppKit Click + Double-Click + Shift/Cmd-Click + Live Drag Trigger Overlay

internal struct SidebarItemInteractionOverlay: NSViewRepresentable {
    let dragSession: SidebarDragSession
    var feedback: TabFeedback? = nil
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onStartDrag: @MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.dragSession = dragSession
        view.feedback = feedback
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onStartDrag = onStartDrag
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.dragSession = dragSession
        nsView.feedback = feedback
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onStartDrag = onStartDrag
    }
}

internal final class SidebarItemInteractionNSView: NSView {
    weak var dragSession: SidebarDragSession?
    weak var feedback: TabFeedback?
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
        feedback?.contact = UnitPoint(x: point.x / max(bounds.width, 1), y: isFlipped ? y : 1 - y)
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
