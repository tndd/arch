import AppKit
import SwiftUI

// MARK: - Sidebar Coordinate Host NSView (Top-Left Flipped Coordinates Matching SwiftUI)

internal struct SidebarDragHostRepresentable: NSViewRepresentable {
    let dragSession: SidebarDragSession

    func makeNSView(context: Context) -> SidebarDragHostNSView {
        let view = SidebarDragHostNSView()
        dragSession.dragHostView = view
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostNSView, context: Context) {
        dragSession.dragHostView = nsView
    }
}

internal final class SidebarDragHostNSView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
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
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onStartDrag: @MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.dragSession = dragSession
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onStartDrag = onStartDrag
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.dragSession = dragSession
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onStartDrag = onStartDrag
    }
}

internal final class SidebarItemInteractionNSView: NSView {
    weak var dragSession: SidebarDragSession?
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
            super.rightMouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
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
                onDoubleClick()
            } else {
                onClick?(modifiers)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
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
