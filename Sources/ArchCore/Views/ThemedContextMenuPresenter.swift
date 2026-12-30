import AppKit
import SwiftUI

// MARK: - Presenter (Floating NSPanel Stack with Submenu Support)

@MainActor
public final class ThemedContextMenuPresenter {
    public static let shared = ThemedContextMenuPresenter()

    public static let menuMinWidth: CGFloat = 228
    public static let menuMaxWidth: CGFloat = 300
    public static let submenuMinWidth: CGFloat = 190
    private static let screenPadding: CGFloat = 8
    private static let submenuOverlap: CGFloat = 4

    private var rootPanel: ThemedContextMenuPanel?
    private var submenuPanel: ThemedContextMenuPanel?
    private var rootViewModel: ThemedContextMenuViewModel?
    private var submenuViewModel: ThemedContextMenuViewModel?
    private var activeTheme: ThemedContextMenuTheme?

    nonisolated(unsafe) private var mouseMonitor: Any?
    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

    private var onDismiss: (() -> Void)?
    private var anchorRect: CGRect?
    private init() {}

    static func menuAnchor(rect: CGRect, size: CGSize, visibleFrame: CGRect) -> CGPoint {
        let below = rect.minY - 4
        let above = rect.maxY + 4
        let flip = below - size.height < visibleFrame.minY + screenPadding &&
            visibleFrame.maxY - above > below - visibleFrame.minY
        let x = rect.minX + size.width > visibleFrame.maxX - screenPadding ? rect.maxX - size.width : rect.minX
        return CGPoint(x: x, y: flip ? above + size.height : below)
    }


    public var isPresented: Bool {
        rootPanel != nil
    }

    /// Computes a clamped top-left-aware screen origin (AppKit bottom-left coordinates)
    /// so a menu of `size` spawned at `anchor` stays cleanly inside `visibleFrame`.
    nonisolated public static func clampedMenuOrigin(
        anchor: CGPoint,
        size: CGSize,
        visibleFrame: CGRect,
        padding: CGFloat = 8
    ) -> CGPoint {
        var x = anchor.x
        var y = anchor.y - size.height

        let minX = visibleFrame.minX + padding
        let maxX = visibleFrame.maxX - size.width - padding
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - size.height - padding

        if maxX >= minX {
            x = min(max(x, minX), maxX)
        } else {
            x = minX
        }
        if maxY >= minY {
            y = min(max(y, minY), maxY)
        } else {
            y = maxY
        }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Computes the origin for a submenu panel adjacent to `rowScreenRect`, flipping to
    /// the left side of `parentFrame` when there is insufficient space on the right.
    nonisolated public static func submenuOrigin(
        parentFrame: CGRect,
        rowScreenRect: CGRect,
        submenuSize: CGSize,
        visibleFrame: CGRect,
        padding: CGFloat = 8,
        overlap: CGFloat = 4
    ) -> CGPoint {
        let rightX = parentFrame.maxX - overlap
        let leftX = parentFrame.minX - submenuSize.width + overlap
        let x: CGFloat
        if rightX + submenuSize.width <= visibleFrame.maxX - padding {
            x = rightX
        } else if leftX >= visibleFrame.minX + padding {
            x = leftX
        } else {
            x = max(visibleFrame.minX + padding, visibleFrame.maxX - submenuSize.width - padding)
        }

        // Align submenu top slightly above the hovered row to account for top menu padding.
        let desiredTop = rowScreenRect.maxY + 6
        var y = desiredTop - submenuSize.height
        let minY = visibleFrame.minY + padding
        let maxY = visibleFrame.maxY - submenuSize.height - padding
        if maxY >= minY {
            y = min(max(y, minY), maxY)
        } else {
            y = maxY
        }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    public func show(
        entries: [ThemedContextMenuEntry],
        theme: ThemedContextMenuTheme,
        at event: NSEvent
    ) {
        let screenPoint: CGPoint
        if let window = event.window {
            screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        } else {
            screenPoint = NSEvent.mouseLocation
        }
        show(entries: entries, theme: theme, atScreenPoint: screenPoint)
    }

    public func show(
        entries: [ThemedContextMenuEntry],
        theme: ThemedContextMenuTheme,
        atScreenPoint screenPoint: CGPoint,
        anchorRect: CGRect? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        dismiss()
        let cleaned = normalizeDividers(entries)
        guard !cleaned.isEmpty else { return }

        self.anchorRect = anchorRect
        self.onDismiss = onDismiss
        activeTheme = theme

        let vm = ThemedContextMenuViewModel(
            entries: cleaned,
            theme: theme,
            minWidth: Self.menuMinWidth,
            maxWidth: Self.menuMaxWidth,
            onTriggerAction: { [weak self] action in
                self?.dismiss()
                action()
            },
            onHoverSubmenu: { [weak self] entryID, subItems, rowLocalRect in
                self?.showSubmenu(parentID: entryID, items: subItems, rowLocalRect: rowLocalRect)
            },
            onHoverNonSubmenu: { [weak self] in
                self?.closeSubmenu()
            }
        )
        rootViewModel = vm

        let screen = screenContaining(point: screenPoint) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = makePanel(viewModel: vm, isDark: theme.isDark, visibleFrame: visibleFrame)
        let size = panel.frame.size
        let anchor = anchorRect.map { Self.menuAnchor(rect: $0, size: size, visibleFrame: visibleFrame) } ?? screenPoint
        let origin = Self.clampedMenuOrigin(anchor: anchor, size: size, visibleFrame: visibleFrame, padding: Self.screenPadding)

        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        present(panel)
        rootPanel = panel

        installMonitors()
    }

    public func dismiss() {
        closeSubmenu()

        if let panel = rootPanel {
            panel.orderOut(nil)
            rootPanel = nil
        }
        rootViewModel = nil
        activeTheme = nil
        anchorRect = nil
        onDismiss?()
        onDismiss = nil
        removeMonitors()
    }

    private func closeSubmenu() {
        if let sub = submenuPanel {
            sub.orderOut(nil)
            submenuPanel = nil
        }
        submenuViewModel = nil
        rootViewModel?.openSubmenuID = nil
    }

    private func showSubmenu(parentID: UUID, items: [ThemedContextMenuEntry], rowLocalRect: CGRect) {
        guard let rootPanel, let theme = activeTheme else { return }
        if rootViewModel?.openSubmenuID == parentID && submenuPanel != nil {
            return
        }
        closeSubmenu()

        let cleaned = normalizeDividers(items)
        guard !cleaned.isEmpty else { return }

        rootViewModel?.openSubmenuID = parentID

        let vm = ThemedContextMenuViewModel(
            entries: cleaned,
            theme: theme,
            minWidth: Self.submenuMinWidth,
            maxWidth: Self.menuMaxWidth,
            onTriggerAction: { [weak self] action in
                self?.dismiss()
                action()
            },
            onHoverSubmenu: { _, _, _ in },
            onHoverNonSubmenu: {}
        )
        submenuViewModel = vm


        let parentFrame = rootPanel.frame
        // Convert SwiftUI top-left local rect to AppKit bottom-left screen rect
        let rowScreenRect = CGRect(
            x: parentFrame.minX + rowLocalRect.minX,
            y: parentFrame.maxY - rowLocalRect.maxY,
            width: rowLocalRect.width,
            height: rowLocalRect.height
        )

        let screen = screenContaining(point: CGPoint(x: parentFrame.midX, y: parentFrame.midY)) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = makePanel(viewModel: vm, isDark: theme.isDark, visibleFrame: visibleFrame)
        let size = panel.frame.size
        let origin = Self.submenuOrigin(
            parentFrame: parentFrame,
            rowScreenRect: rowScreenRect,
            submenuSize: size,
            visibleFrame: visibleFrame,
            padding: Self.screenPadding,
            overlap: Self.submenuOverlap
        )

        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        present(panel)
        submenuPanel = panel
    }

    private func present(_ panel: NSPanel) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
    }

    private func makePanel(viewModel: ThemedContextMenuViewModel, isDark: Bool, visibleFrame: CGRect) -> ThemedContextMenuPanel {
        let hosting = NSHostingView(rootView: ThemedContextMenuView(viewModel: viewModel, heightLimit: min(520, visibleFrame.height - 2 * Self.screenPadding)))
        hosting.sizingOptions = [.minSize, .intrinsicContentSize]

        let panel = ThemedContextMenuPanel(
            contentRect: CGRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        panel.contentView = hosting
        return panel
    }

    private func screenContaining(point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func normalizeDividers(_ entries: [ThemedContextMenuEntry]) -> [ThemedContextMenuEntry] {
        var result: [ThemedContextMenuEntry] = []
        for entry in entries {
            if case .divider = entry {
                if result.isEmpty { continue }
                if case .divider = result.last { continue }
            }
            result.append(entry)
        }
        while let last = result.last, case .divider = last {
            result.removeLast()
        }
        return result
    }

    private func isPointInsideAnyPanel(_ screenPoint: CGPoint) -> Bool {
        if let rootPanel, rootPanel.frame.contains(screenPoint) {
            return true
        }
        if let submenuPanel, submenuPanel.frame.contains(screenPoint) {
            return true
        }
        return false
    }

    private func installMonitors() {
        removeMonitors()

        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, self.isPresented else { return event }
            let screenPoint: CGPoint
            if let win = event.window {
                screenPoint = win.convertPoint(toScreen: event.locationInWindow)
            } else {
                screenPoint = NSEvent.mouseLocation
            }
            if self.anchorRect?.contains(screenPoint) == true {
                self.dismiss()
                return nil
            }
            if !self.isPointInsideAnyPanel(screenPoint) {
                self.dismiss()
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPresented else { return event }
            if event.modifierFlags.contains(.command) || event.keyCode == 48 {
                self.dismiss()
                return event
            }
            switch event.keyCode {
            case 53: // Escape
                if self.submenuPanel != nil {
                    self.closeSubmenu()
                } else {
                    self.dismiss()
                }
                return nil
            case 125: // Down arrow
                self.activeViewModel?.moveHighlight(by: 1)
                return nil
            case 126: // Up arrow
                self.activeViewModel?.moveHighlight(by: -1)
                return nil
            case 124: // Right arrow
                if self.submenuPanel == nil {
                    self.rootViewModel?.openHighlightedSubmenu()
                    return nil
                }
                return nil
            case 123: // Left arrow
                if self.submenuPanel != nil {
                    self.closeSubmenu()
                    return nil
                }
                return nil
            case 36, 76: // Return / Enter
                if let vm = self.activeViewModel, vm.activateHighlighted() {
                    return nil
                }
                self.dismiss()
                return nil
            default:
                return event
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.dismiss()
            }
        }
    }

    private var activeViewModel: ThemedContextMenuViewModel? {
        submenuViewModel ?? rootViewModel
    }

    private func removeMonitors() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

private final class ThemedContextMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
