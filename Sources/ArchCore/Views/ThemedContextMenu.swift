import AppKit
import SwiftUI

// MARK: - Theme Model

public struct ThemedContextMenuTheme: Equatable, Sendable {
    public let isDark: Bool
    public let primaryColor: RGBAColor
    public let secondaryColor: RGBAColor

    public init(isDark: Bool, primaryColor: RGBAColor, secondaryColor: RGBAColor) {
        self.isDark = isDark
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
    }

    @MainActor
    public static func from(store: BrowserStore) -> ThemedContextMenuTheme {
        let isSystemDark = store.isSystemDarkMode
        let space = store.activeSpace
        return ThemedContextMenuTheme(
            isDark: space.effectiveIsDark(isSystemDarkMode: isSystemDark),
            primaryColor: space.effectivePrimaryColor(isSystemDarkMode: isSystemDark),
            secondaryColor: space.effectiveSecondaryColor(isSystemDarkMode: isSystemDark)
        )
    }

    public var primaryNSColor: NSColor {
        NSColor(srgbRed: primaryColor.red, green: primaryColor.green, blue: primaryColor.blue, alpha: 1.0)
    }

    public var secondaryNSColor: NSColor {
        NSColor(srgbRed: secondaryColor.red, green: secondaryColor.green, blue: secondaryColor.blue, alpha: 1.0)
    }

    public var backgroundTopColor: Color {
        if isDark {
            let base = Color(red: 0.11, green: 0.11, blue: 0.14)
            let tinted = Color(
                red: primaryColor.red * 0.28 + 0.08,
                green: primaryColor.green * 0.28 + 0.08,
                blue: primaryColor.blue * 0.28 + 0.11
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.55, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(0.90)
        } else {
            let base = Color(red: 0.97, green: 0.97, blue: 0.985)
            let tinted = Color(
                red: primaryColor.red * 0.14 + 0.86,
                green: primaryColor.green * 0.14 + 0.86,
                blue: primaryColor.blue * 0.14 + 0.86
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.45, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(0.92)
        }
    }

    public var backgroundBottomColor: Color {
        if isDark {
            let base = Color(red: 0.09, green: 0.09, blue: 0.12)
            let tinted = Color(
                red: secondaryColor.red * 0.26 + 0.07,
                green: secondaryColor.green * 0.26 + 0.07,
                blue: secondaryColor.blue * 0.26 + 0.10
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.55, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(0.93)
        } else {
            let base = Color(red: 0.94, green: 0.94, blue: 0.965)
            let tinted = Color(
                red: secondaryColor.red * 0.14 + 0.86,
                green: secondaryColor.green * 0.14 + 0.86,
                blue: secondaryColor.blue * 0.14 + 0.86
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.45, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(0.95)
        }
    }

    public var borderColor: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.13)
    }

    public var innerHighlightColor: Color {
        isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.65)
    }

    public var dividerColor: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    public var primaryTextColor: Color {
        isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.88)
    }

    public var secondaryTextColor: Color {
        isDark ? Color.white.opacity(0.46) : Color.black.opacity(0.45)
    }

    public var iconColor: Color {
        isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.62)
    }

    public var hoverFillColor: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.075)
    }

    public var destructiveColor: Color {
        isDark ? Color(red: 1.0, green: 0.46, blue: 0.46) : Color(red: 0.82, green: 0.18, blue: 0.18)
    }

    public var destructiveHoverFillColor: Color {
        isDark ? Color(red: 1.0, green: 0.35, blue: 0.35).opacity(0.16) : Color(red: 0.88, green: 0.20, blue: 0.20).opacity(0.10)
    }
}

// MARK: - Menu Entry Models

public struct ThemedContextMenuAction {
    public let id: UUID = UUID()
    public let title: String
    public let systemImage: String?
    public let swatchColor: Color?
    public let isChecked: Bool
    public let shortcutHint: String?
    public let isDestructive: Bool
    public let action: @MainActor () -> Void

    public init(
        title: String,
        systemImage: String? = nil,
        swatchColor: Color? = nil,
        isChecked: Bool = false,
        shortcutHint: String? = nil,
        isDestructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.swatchColor = swatchColor
        self.isChecked = isChecked
        self.shortcutHint = shortcutHint
        self.isDestructive = isDestructive
        self.action = action
    }
}

public enum ThemedContextMenuEntry {
    case item(ThemedContextMenuAction)
    case submenu(id: UUID = UUID(), title: String, systemImage: String? = nil, items: [ThemedContextMenuEntry])
    case divider

    public static func item(
        _ title: String,
        systemImage: String? = nil,
        swatchColor: Color? = nil,
        isChecked: Bool = false,
        shortcutHint: String? = nil,
        isDestructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> ThemedContextMenuEntry {
        .item(ThemedContextMenuAction(
            title: title,
            systemImage: systemImage,
            swatchColor: swatchColor,
            isChecked: isChecked,
            shortcutHint: shortcutHint,
            isDestructive: isDestructive,
            action: action
        ))
    }

    public static func submenu(
        _ title: String,
        systemImage: String? = nil,
        items: [ThemedContextMenuEntry]
    ) -> ThemedContextMenuEntry {
        .submenu(id: UUID(), title: title, systemImage: systemImage, items: items)
    }

    public var isInteractive: Bool {
        if case .divider = self { return false }
        return true
    }

    public var entryID: UUID? {
        switch self {
        case .item(let action): return action.id
        case .submenu(let id, _, _, _): return id
        case .divider: return nil
        }
    }
}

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
    private var dismissWorkItem: DispatchWorkItem?

    private init() {}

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
        atScreenPoint screenPoint: CGPoint
    ) {
        dismiss()
        let cleaned = normalizeDividers(entries)
        guard !cleaned.isEmpty else { return }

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

        let panel = makePanel(viewModel: vm, isDark: theme.isDark)
        let size = panel.contentView?.fittingSize ?? CGSize(width: Self.menuMinWidth, height: 120)
        let screen = screenContaining(point: screenPoint) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = Self.clampedMenuOrigin(anchor: screenPoint, size: size, visibleFrame: visibleFrame, padding: Self.screenPadding)

        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        rootPanel = panel

        installMonitors()
    }

    public func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        closeSubmenu()

        if let panel = rootPanel {
            panel.orderOut(nil)
            rootPanel = nil
        }
        rootViewModel = nil
        activeTheme = nil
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

        let panel = makePanel(viewModel: vm, isDark: theme.isDark)
        let size = panel.contentView?.fittingSize ?? CGSize(width: Self.submenuMinWidth, height: 80)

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
        let origin = Self.submenuOrigin(
            parentFrame: parentFrame,
            rowScreenRect: rowScreenRect,
            submenuSize: size,
            visibleFrame: visibleFrame,
            padding: Self.screenPadding,
            overlap: Self.submenuOverlap
        )

        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        submenuPanel = panel
    }

    private func makePanel(viewModel: ThemedContextMenuViewModel, isDark: Bool) -> ThemedContextMenuPanel {
        let hosting = NSHostingView(rootView: ThemedContextMenuView(viewModel: viewModel))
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
            if !self.isPointInsideAnyPanel(screenPoint) {
                self.dismiss()
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPresented else { return event }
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

// MARK: - View Model

@MainActor
@Observable
private final class ThemedContextMenuViewModel {
    let entries: [ThemedContextMenuEntry]
    let theme: ThemedContextMenuTheme
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onTriggerAction: @MainActor (@escaping @MainActor () -> Void) -> Void
    let onHoverSubmenu: @MainActor (UUID, [ThemedContextMenuEntry], CGRect) -> Void
    let onHoverNonSubmenu: @MainActor () -> Void

    var highlightedID: UUID?
    var openSubmenuID: UUID?
    var rowFrames: [UUID: CGRect] = [:]

    init(
        entries: [ThemedContextMenuEntry],
        theme: ThemedContextMenuTheme,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        onTriggerAction: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
        onHoverSubmenu: @escaping @MainActor (UUID, [ThemedContextMenuEntry], CGRect) -> Void,
        onHoverNonSubmenu: @escaping @MainActor () -> Void
    ) {
        self.entries = entries
        self.theme = theme
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.onTriggerAction = onTriggerAction
        self.onHoverSubmenu = onHoverSubmenu
        self.onHoverNonSubmenu = onHoverNonSubmenu
    }

    func moveHighlight(by delta: Int) {
        let interactiveIDs = entries.compactMap { $0.isInteractive ? $0.entryID : nil }
        guard !interactiveIDs.isEmpty else { return }
        if let current = highlightedID, let idx = interactiveIDs.firstIndex(of: current) {
            let next = (idx + delta + interactiveIDs.count) % interactiveIDs.count
            highlightedID = interactiveIDs[next]
        } else {
            highlightedID = delta >= 0 ? interactiveIDs.first : interactiveIDs.last
        }
    }

    func openHighlightedSubmenu() {
        guard let highlightedID else { return }
        for entry in entries {
            if case .submenu(let id, _, _, let items) = entry, id == highlightedID {
                let rect = rowFrames[id] ?? CGRect(x: 0, y: 0, width: minWidth, height: 28)
                onHoverSubmenu(id, items, rect)
                return
            }
        }
    }

    func activateHighlighted() -> Bool {
        guard let highlightedID else { return false }
        for entry in entries {
            switch entry {
            case .item(let action) where action.id == highlightedID:
                onTriggerAction(action.action)
                return true
            case .submenu(let id, _, _, let items) where id == highlightedID:
                let rect = rowFrames[id] ?? CGRect(x: 0, y: 0, width: minWidth, height: 28)
                onHoverSubmenu(id, items, rect)
                return true
            default:
                continue
            }
        }
        return false
    }
}

// MARK: - SwiftUI Menu View

private struct ThemedContextMenuView: View {
    @Bindable var viewModel: ThemedContextMenuViewModel

    nonisolated private static let coordinateSpaceName = "ThemedContextMenuSpace"

    var body: some View {
        let theme = viewModel.theme
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(viewModel.entries.enumerated()), id: \.offset) { _, entry in
                switch entry {
                case .divider:
                    Rectangle()
                        .fill(theme.dividerColor)
                        .frame(height: 1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)

                case .item(let action):
                    itemRow(action: action, theme: theme)

                case .submenu(let id, let title, let systemImage, let items):
                    submenuRow(id: id, title: title, systemImage: systemImage, items: items, theme: theme)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(minWidth: viewModel.minWidth, maxWidth: viewModel.maxWidth, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .background {
            ZStack {
                MenuVibrancyBackdrop(isDark: theme.isDark)
                LinearGradient(
                    colors: [theme.backgroundTopColor, theme.backgroundBottomColor],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .clipShape(shape)
        }
        .overlay {
            shape
                .strokeBorder(theme.borderColor, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay {
            shape
                .inset(by: 1)
                .strokeBorder(theme.innerHighlightColor, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
    }

    private func itemRow(action: ThemedContextMenuAction, theme: ThemedContextMenuTheme) -> some View {
        let isHighlighted = viewModel.highlightedID == action.id
        let textColor = action.isDestructive ? theme.destructiveColor : theme.primaryTextColor
        let iconColor = action.isDestructive ? theme.destructiveColor.opacity(0.92) : theme.iconColor
        let hoverFill = action.isDestructive ? theme.destructiveHoverFillColor : theme.hoverFillColor

        return HStack(spacing: 10) {
            leadingVisual(
                systemImage: action.systemImage,
                swatchColor: action.swatchColor,
                isChecked: action.isChecked,
                iconColor: iconColor,
                theme: theme
            )

            Text(action.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 14)

            if let shortcut = action.shortcutHint, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? hoverFill : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { hovering in
            if hovering {
                viewModel.highlightedID = action.id
                viewModel.onHoverNonSubmenu()
            } else if viewModel.highlightedID == action.id {
                viewModel.highlightedID = nil
            }
        }
        .onTapGesture {
            viewModel.onTriggerAction(action.action)
        }
    }

    private func submenuRow(
        id: UUID,
        title: String,
        systemImage: String?,
        items: [ThemedContextMenuEntry],
        theme: ThemedContextMenuTheme
    ) -> some View {
        let isHighlighted = viewModel.highlightedID == id || viewModel.openSubmenuID == id

        return HStack(spacing: 10) {
            leadingVisual(
                systemImage: systemImage,
                swatchColor: nil,
                isChecked: false,
                iconColor: theme.iconColor,
                theme: theme
            )

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 14)

            Image(systemName: "chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.secondaryTextColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? theme.hoverFillColor : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Self.coordinateSpaceName))
        } action: { rect in
            viewModel.rowFrames[id] = rect
        }
        .onHover { hovering in
            if hovering {
                viewModel.highlightedID = id
                let rect = viewModel.rowFrames[id] ?? CGRect(x: 0, y: 0, width: viewModel.minWidth, height: 28)
                viewModel.onHoverSubmenu(id, items, rect)
            } else if viewModel.highlightedID == id && viewModel.openSubmenuID != id {
                viewModel.highlightedID = nil
            }
        }
        .onTapGesture {
            let rect = viewModel.rowFrames[id] ?? CGRect(x: 0, y: 0, width: viewModel.minWidth, height: 28)
            viewModel.onHoverSubmenu(id, items, rect)
        }
    }

    @ViewBuilder
    private func leadingVisual(
        systemImage: String?,
        swatchColor: Color?,
        isChecked: Bool,
        iconColor: Color,
        theme: ThemedContextMenuTheme
    ) -> some View {
        ZStack {
            if let swatchColor {
                Circle()
                    .fill(swatchColor)
                    .frame(width: 13, height: 13)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(theme.isDark ? 0.25 : 0.16), lineWidth: 0.75)
                    )
                    .overlay {
                        if isChecked {
                            Image(systemName: "checkmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.96))
                        }
                    }
            } else if isChecked {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(iconColor)
            }
        }
        .frame(width: 16, height: 16)
    }
}

private struct MenuVibrancyBackdrop: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = isDark ? .hudWindow : .popover
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = isDark ? .hudWindow : .popover
        nsView.state = .active
    }
}

// MARK: - SwiftUI Right-Click Modifier (Non-Blocking Local Monitor)

extension View {
    /// Attaches a themed custom context menu without interfering with left-clicks, drags,
    /// hovers, or scrolling inside the view hierarchy.
    public func themedContextMenu(
        theme: @escaping @MainActor () -> ThemedContextMenuTheme,
        entries: @escaping @MainActor () -> [ThemedContextMenuEntry]
    ) -> some View {
        background(
            ThemedContextMenuTriggerHost(themeProvider: theme, entriesProvider: entries)
                .allowsHitTesting(false)
        )
    }
}

private struct ThemedContextMenuTriggerHost: NSViewRepresentable {
    let themeProvider: @MainActor () -> ThemedContextMenuTheme
    let entriesProvider: @MainActor () -> [ThemedContextMenuEntry]

    func makeNSView(context: Context) -> ThemedContextMenuTriggerNSView {
        let view = ThemedContextMenuTriggerNSView()
        view.themeProvider = themeProvider
        view.entriesProvider = entriesProvider
        return view
    }

    func updateNSView(_ nsView: ThemedContextMenuTriggerNSView, context: Context) {
        nsView.themeProvider = themeProvider
        nsView.entriesProvider = entriesProvider
    }

    static func dismantleNSView(_ nsView: ThemedContextMenuTriggerNSView, coordinator: ()) {
        nsView.unregister()
    }
}

@MainActor
private final class ThemedContextMenuRegistry {
    static let shared = ThemedContextMenuRegistry()

    private struct WeakEntry {
        weak var view: ThemedContextMenuTriggerNSView?
    }

    private var entries: [WeakEntry] = []
    nonisolated(unsafe) private var rightClickMonitor: Any?

    func register(_ view: ThemedContextMenuTriggerNSView) {
        entries.removeAll { $0.view == nil || $0.view === view }
        entries.append(WeakEntry(view: view))
        installMonitorIfNeeded()
    }

    func unregister(_ view: ThemedContextMenuTriggerNSView) {
        entries.removeAll { $0.view == nil || $0.view === view }
        if entries.isEmpty, let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickMonitor = nil
        }
    }

    private func installMonitorIfNeeded() {
        guard rightClickMonitor == nil else { return }
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleRightClick(event)
        }
    }

    private func handleRightClick(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window else { return event }
        entries.removeAll { $0.view == nil }

        // Pick the smallest (most specific) visible trigger view containing the click point.
        var best: (view: ThemedContextMenuTriggerNSView, area: CGFloat)?
        for entry in entries {
            guard let view = entry.view,
                  view.window === window,
                  !view.isHiddenOrHasHiddenAncestor,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else { continue }
            let local = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(local) else { continue }
            let area = view.bounds.width * view.bounds.height
            if let current = best {
                if area < current.area {
                    best = (view, area)
                }
            } else {
                best = (view, area)
            }
        }

        guard let target = best?.view,
              let theme = target.themeProvider?(),
              let menuEntries = target.entriesProvider?(),
              !menuEntries.isEmpty else {
            return event
        }

        ThemedContextMenuPresenter.shared.show(entries: menuEntries, theme: theme, at: event)
        return nil
    }
}

private final class ThemedContextMenuTriggerNSView: NSView {
    var themeProvider: (@MainActor () -> ThemedContextMenuTheme)?
    var entriesProvider: (@MainActor () -> [ThemedContextMenuEntry])?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ThemedContextMenuRegistry.shared.register(self)
        } else {
            ThemedContextMenuRegistry.shared.unregister(self)
        }
    }

    func unregister() {
        ThemedContextMenuRegistry.shared.unregister(self)
    }
}
