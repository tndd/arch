import AppKit
import SwiftUI

/// Dedicated native AppKit drag strip for moving the frameless window from safe chrome areas
/// (such as the sidebar top header bar or outer window bezel) without interfering with item drag-and-drop.
public struct WindowDragRegionView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    public func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

public final class WindowDragNSView: NSView {
    public override var mouseDownCanMoveWindow: Bool {
        !(window?.styleMask.contains(.fullScreen) ?? false)
    }

    public override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        if event.clickCount == 2 {
            window.performZoom(nil)
            return
        }

        // Wait for actual drag movement (>= 2pt) before entering AppKit's window-drag loop
        // so plain single clicks in header/footer chrome exit cleanly on mouseUp.
        // Never block `until: .distantFuture` because menu/popover dismissal can swallow a mouseUp.
        guard (NSEvent.pressedMouseButtons & 1) != 0 else { return }
        let origin = event.locationInWindow
        let deadline = Date(timeIntervalSinceNow: 0.75)
        while Date() < deadline, (NSEvent.pressedMouseButtons & 1) != 0 {
            guard let next = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .appKitDefined],
                until: deadline,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                return
            }
            switch next.type {
            case .leftMouseDragged:
                let dx = next.locationInWindow.x - origin.x
                let dy = next.locationInWindow.y - origin.y
                if hypot(dx, dy) >= 2.0 {
                    window.performDrag(with: event)
                    return
                }
            case .leftMouseUp:
                return
            default:
                // Repost unrelated event and abort tracking so clicks/keys are never swallowed.
                NSApp.postEvent(next, atStart: true)
                return
            }
        }
    }
}

/// Native AppKit sidebar resize handle.
/// Crucially overrides `mouseDownCanMoveWindow = false` so dragging the divider
/// resizes the sidebar smoothly without ever dragging the host NSWindow.
public struct SidebarResizeHandleView: NSViewRepresentable {
    @Binding public var width: CGFloat
    public let minWidth: CGFloat
    public let maxWidth: CGFloat

    public init(width: Binding<CGFloat>, minWidth: CGFloat = 180, maxWidth: CGFloat = 380) {
        self._width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(width: $width, minWidth: minWidth, maxWidth: maxWidth)
    }

    public func makeNSView(context: Context) -> ResizeDividerNSView {
        let view = ResizeDividerNSView()
        let coordinator = context.coordinator
        view.onDragStart = { coordinator.currentWidth }
        view.onDragChanged = { newWidth in
            coordinator.applyWidth(newWidth)
        }
        return view
    }

    public func updateNSView(_ nsView: ResizeDividerNSView, context: Context) {
        context.coordinator.width = $width
        context.coordinator.minWidth = minWidth
        context.coordinator.maxWidth = maxWidth
    }

    @MainActor
    public final class Coordinator {
        var width: Binding<CGFloat>
        var minWidth: CGFloat
        var maxWidth: CGFloat

        init(width: Binding<CGFloat>, minWidth: CGFloat, maxWidth: CGFloat) {
            self.width = width
            self.minWidth = minWidth
            self.maxWidth = maxWidth
        }

        var currentWidth: CGFloat {
            width.wrappedValue
        }

        func applyWidth(_ newWidth: CGFloat) {
            let clamped = min(maxWidth, max(minWidth, newWidth))
            width.wrappedValue = clamped
        }
    }
}

public final class ResizeDividerNSView: NSView {
    public var onDragStart: (() -> CGFloat)?
    public var onDragChanged: ((CGFloat) -> Void)?

    private var initialMouseX: CGFloat = 0
    private var initialWidth: CGFloat = 224
    private var isDragging: Bool = false

    public override var mouseDownCanMoveWindow: Bool {
        false
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    public override func mouseDown(with event: NSEvent) {
        isDragging = true
        initialMouseX = NSEvent.mouseLocation.x
        initialWidth = onDragStart?() ?? 224
        NSCursor.resizeLeftRight.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let delta = NSEvent.mouseLocation.x - initialMouseX
        onDragChanged?(initialWidth + delta)
    }

    public override func mouseUp(with event: NSEvent) {
        isDragging = false
    }
}
