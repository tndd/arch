import AppKit
import SwiftUI

// MARK: - Two-Finger Horizontal Swipe Tracker for Sidebar Space Switching (#89)

/// Pure state machine classifying trackpad two-finger scroll deltas on the sidebar into
/// single-shot Space switch offsets (`+1` next Space / `-1` previous Space), ignoring
/// vertical scrolling and post-release momentum phases.
public struct SidebarSpaceSwipeTracker: Sendable {
    public let horizontalThreshold: CGFloat
    public let dominanceRatio: CGFloat

    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var didTriggerInGesture: Bool = false

    public init(horizontalThreshold: CGFloat = 42, dominanceRatio: CGFloat = 1.35) {
        self.horizontalThreshold = horizontalThreshold
        self.dominanceRatio = dominanceRatio
    }

    public mutating func reset() {
        accumulatedX = 0
        accumulatedY = 0
        didTriggerInGesture = false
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
    let canSwipeSpaces: Bool
    let onSwipeSpace: @MainActor (Int) -> Void

    func makeNSView(context: Context) -> SidebarDragHostNSView {
        let view = SidebarDragHostNSView()
        dragSession.dragHostView = view
        view.dragSession = dragSession
        view.canSwipeSpaces = canSwipeSpaces
        view.onSwipeSpace = onSwipeSpace
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostNSView, context: Context) {
        dragSession.dragHostView = nsView
        nsView.dragSession = dragSession
        nsView.canSwipeSpaces = canSwipeSpaces
        nsView.onSwipeSpace = onSwipeSpace
        nsView.installSwipeMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: SidebarDragHostNSView, coordinator: ()) {
        nsView.removeSwipeMonitor()
    }
}

internal final class SidebarDragHostNSView: NSView {
    override var isFlipped: Bool { true }

    weak var dragSession: SidebarDragSession?
    var canSwipeSpaces: Bool = false
    var onSwipeSpace: (@MainActor (Int) -> Void)?

    private var swipeTracker = SidebarSpaceSwipeTracker()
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
                }
                return event
            }
            if let offset = self.swipeTracker.consume(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas
            ) {
                self.onSwipeSpace?(offset)
                return nil
            }
            return event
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
