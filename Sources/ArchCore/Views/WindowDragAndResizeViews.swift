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

/// サイドバーの右端のつまみ。
public struct SidebarResizeHandleView: NSViewRepresentable {
    @Binding public var width: CGFloat
    public let minWidth: CGFloat
    public let maxWidth: CGFloat

    public init(width: Binding<CGFloat>, minWidth: CGFloat = 180, maxWidth: CGFloat = 380) {
        self._width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
    }

    public func makeNSView(context: Context) -> ResizeDividerNSView {
        let view = ResizeDividerNSView()
        view.lineAnchor = 1
        return view
    }

    public func updateNSView(_ nsView: ResizeDividerNSView, context: Context) {
        let width = $width, limits = (minWidth, maxWidth)
        nsView.allowedOffsets = { (limits.0 - width.wrappedValue)...(limits.1 - width.wrappedValue) }
        nsView.onCommit = { width.wrappedValue = min(limits.1, max(limits.0, width.wrappedValue + $0)) }
    }
}

/// 境界を動かすつまみ。
///
/// 動かしている間は境界の線だけを手に付けて動かし、配置は離した時に一度だけ行う。
/// 1 段ごとに幅を変えると、窓全体の配置とページの組み直しが毎回走る。
public final class ResizeDividerNSView: NSView {
    private static let lineWidth: CGFloat = 3

    /// 今の位置から動かせる範囲。
    var allowedOffsets: () -> ClosedRange<CGFloat> = { 0...0 }
    /// 離した時に、動かした量を受け取る。
    var onCommit: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    /// 線を出す位置。0 が左端、1 が右端。
    var lineAnchor: CGFloat = 0.5

    private(set) var line: CALayer?
    private var drag: (startX: CGFloat, range: ClosedRange<CGFloat>)?
    private var offset: CGFloat = 0

    /// 窓ごと動かさない。
    public override var mouseDownCanMoveWindow: Bool { false }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { endDrag() }
    }

    public override func mouseDown(with event: NSEvent) {
        endDrag()
        if event.clickCount == 2, let onDoubleClick { return onDoubleClick() }
        drag = (event.locationInWindow.x, allowedOffsets())
        NSCursor.resizeLeftRight.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let moved = event.locationInWindow.x - drag.startX
        offset = min(drag.range.upperBound, max(drag.range.lowerBound, moved))
        moveLine()
    }

    public override func mouseUp(with event: NSEvent) {
        let moved = drag == nil ? 0 : offset
        endDrag()
        if abs(moved) > 0.1 { onCommit?(moved) }
    }

    private func endDrag() {
        drag = nil
        offset = 0
        line?.removeFromSuperlayer()
        line = nil
    }

    /// 隣の面に隠れないよう、窓の中身のいちばん上に重ねる。
    private func moveLine() {
        guard let content = window?.contentView, let root = content.layer else { return }
        let edge = NSRect(
            x: (bounds.width * lineAnchor - Self.lineWidth / 2).rounded(), y: 8,
            width: Self.lineWidth, height: max(0, bounds.height - 16)
        )
        var frame = content.convertToLayer(convert(edge, to: content))
        frame.origin.x += offset
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let line = line ?? makeLine(in: root)
        line.frame = frame
        CATransaction.commit()
    }

    private func makeLine(in root: CALayer) -> CALayer {
        let made = CALayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            made.backgroundColor = NSColor.controlAccentColor.cgColor
        }
        made.cornerRadius = Self.lineWidth / 2
        made.zPosition = 10_000
        root.addSublayer(made)
        line = made
        return made
    }
}
