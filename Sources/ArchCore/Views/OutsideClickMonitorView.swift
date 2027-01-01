import AppKit
import SwiftUI

/// Pass-through NSView anchored to the command bar card bounds that dismisses
/// the command bar when clicking outside while letting the click proceed immediately.
internal struct OutsideClickMonitorView: NSViewRepresentable {
    let onOutsideClick: @MainActor () -> Void

    func makeNSView(context: Context) -> OutsideClickAnchorNSView {
        let view = OutsideClickAnchorNSView()
        view.onOutsideClick = onOutsideClick
        return view
    }

    func updateNSView(_ nsView: OutsideClickAnchorNSView, context: Context) {
        nsView.onOutsideClick = onOutsideClick
        nsView.installMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: OutsideClickAnchorNSView, coordinator: ()) {
        nsView.removeMonitor()
    }
}

internal final class OutsideClickAnchorNSView: NSView {
    var onOutsideClick: (@MainActor () -> Void)?
    nonisolated(unsafe) private var mouseMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    func installMonitorIfNeeded() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            if !self.bounds.contains(localPoint) {
                let callback = self.onOutsideClick
                // Defer dismissal to the next main-queue turn so AppKit delivers this
                // mouseDown directly to the target view (e.g. a sidebar tab or tile)
                // before SwiftUI tears down the CommandBar view hierarchy and resigns
                // the text field's first responder.
                DispatchQueue.main.async {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        callback?()
                    }
                }
            }
            return event
        }
    }

    func removeMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    deinit {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
    }
}
