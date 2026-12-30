import AppKit
import SwiftUI

// MARK: - Theme Model

public struct ThemedContextMenuTheme: Equatable, Sendable {
    private var tintOpacity = 0.70
    var appearance: AppearanceSettings?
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
        var theme = ThemedContextMenuTheme(
            isDark: space.effectiveIsDark(isSystemDarkMode: isSystemDark),
            primaryColor: space.effectivePrimaryColor(isSystemDarkMode: isSystemDark),
            secondaryColor: space.effectiveSecondaryColor(isSystemDarkMode: isSystemDark)
        )
        theme.appearance = store.appearanceSettings
        theme.tintOpacity = space.isSidebarBlurEnabled ? min(0.92, max(0.36, space.sidebarThemeOpacity + 0.08)) : 0.96
        return theme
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
                .opacity(tintOpacity)
        } else {
            let base = Color(red: 0.97, green: 0.97, blue: 0.985)
            let tinted = Color(
                red: primaryColor.red * 0.14 + 0.86,
                green: primaryColor.green * 0.14 + 0.86,
                blue: primaryColor.blue * 0.14 + 0.86
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.45, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(tintOpacity)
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
                .opacity(tintOpacity)
        } else {
            let base = Color(red: 0.94, green: 0.94, blue: 0.965)
            let tinted = Color(
                red: secondaryColor.red * 0.14 + 0.86,
                green: secondaryColor.green * 0.14 + 0.86,
                blue: secondaryColor.blue * 0.14 + 0.86
            )
            return Color(nsColor: NSColor(base).blended(withFraction: 0.45, of: NSColor(tinted)) ?? NSColor(base))
                .opacity(tintOpacity)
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

    /// Keyed by `ObjectIdentifier` so registering/unregistering rows in large lists stays O(1) (#145).
    private var entries: [ObjectIdentifier: WeakEntry] = [:]
    nonisolated(unsafe) private var rightClickMonitor: Any?

    func register(_ view: ThemedContextMenuTriggerNSView) {
        entries[ObjectIdentifier(view)] = WeakEntry(view: view)
        installMonitorIfNeeded()
    }

    func unregister(_ view: ThemedContextMenuTriggerNSView) {
        entries.removeValue(forKey: ObjectIdentifier(view))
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
        entries = entries.filter { $0.value.view != nil }

        // Pick the smallest (most specific) visible trigger view containing the click point.
        var best: (view: ThemedContextMenuTriggerNSView, area: CGFloat)?
        for entry in entries.values {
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
