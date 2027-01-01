import AppKit
import SwiftUI

// MARK: - View Model

@MainActor
@Observable
internal final class ThemedContextMenuViewModel {
    let entries: [ThemedContextMenuEntry]
    private let interactiveIDs: [UUID]
    let theme: ThemedContextMenuTheme
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onTriggerAction: @MainActor (@escaping @MainActor () -> Void) -> Void
    let onHoverSubmenu: @MainActor (UUID, [ThemedContextMenuEntry], CGRect) -> Void
    let onHoverNonSubmenu: @MainActor () -> Void

    var keyboardTarget: UUID?
    var highlightedID: UUID?
    var openSubmenuID: UUID?
    var rowFrames: [UUID: CGRect] = [:]

    private let mouseLocation: () -> CGPoint
    private let mouseLocationAtOpen: CGPoint

    init(
        entries: [ThemedContextMenuEntry],
        theme: ThemedContextMenuTheme,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        onTriggerAction: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void,
        onHoverSubmenu: @escaping @MainActor (UUID, [ThemedContextMenuEntry], CGRect) -> Void,
        onHoverNonSubmenu: @escaping @MainActor () -> Void,
        mouseLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation }
    ) {
        self.mouseLocation = mouseLocation
        mouseLocationAtOpen = mouseLocation()
        self.entries = entries
        interactiveIDs = entries.compactMap(\.entryID)
        self.theme = theme
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.onTriggerAction = onTriggerAction
        self.onHoverSubmenu = onHoverSubmenu
        self.onHoverNonSubmenu = onHoverNonSubmenu
    }

    /// マウスが指す行を選ぶ。選び直したら true。
    /// メニューがカーソルの下に開いただけでは選ばない。矢印キーの起点が途中の行にずれるため。
    func hover(_ id: UUID) -> Bool {
        guard highlightedID != id, mouseLocation() != mouseLocationAtOpen else { return false }
        highlightedID = id
        return true
    }

    func moveHighlight(by delta: Int) {
        guard !interactiveIDs.isEmpty else { return }
        if let current = highlightedID, let idx = interactiveIDs.firstIndex(of: current) {
            let next = (idx + delta + interactiveIDs.count) % interactiveIDs.count
            highlightedID = interactiveIDs[next]
        } else {
            highlightedID = delta >= 0 ? interactiveIDs.first : interactiveIDs.last
        }
        keyboardTarget = highlightedID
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

internal struct ThemedContextMenuView: View {
    @Bindable var viewModel: ThemedContextMenuViewModel

    nonisolated private static let coordinateSpaceName = "ThemedContextMenuSpace"

    var heightLimit: CGFloat = 520
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder private var rows: some View {
        let theme = viewModel.theme
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(viewModel.entries.enumerated()), id: \.offset) { _, entry in
                switch entry {
                case .heading(let title):
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: ArchMetrics.rowHeight)
                        .accessibilityAddTraits(.isHeader)
                case .divider:
                    Rectangle()
                        .fill(theme.dividerColor)
                        .frame(height: 1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)

                case .item(let action):
                    itemRow(action: action, theme: theme).id(action.id)

                case .submenu(let id, let title, let systemImage, let items):
                    submenuRow(id: id, title: title, systemImage: systemImage, items: items, theme: theme).id(id)
                }
            }
        }
        .padding(ArchMetrics.menuInset)
    }

    var body: some View {
        let theme = viewModel.theme
        let shape = RoundedRectangle(cornerRadius: ArchMetrics.menuRadius, style: .continuous)
        let height = viewModel.entries.reduce(2 * ArchMetrics.menuInset - 2) {
            if case .divider = $1 { return $0 + 11 }
            return $0 + ArchMetrics.rowHeight + 2
        }
        Group {
            if height > heightLimit {
                ScrollViewReader { proxy in
                    ScrollView { rows }
                        .onChange(of: viewModel.keyboardTarget) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                }
                .frame(width: viewModel.maxWidth, height: heightLimit)
            } else {
                rows.frame(minWidth: viewModel.minWidth, maxWidth: viewModel.maxWidth, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .coordinateSpace(name: Self.coordinateSpaceName)
        .background(ArchGlassSurface(theme: theme))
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
                .font(theme.appearance?.uiFont(size: 13, role: .label) ?? .system(size: 13, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 14)

            if let shortcut = action.shortcutHint, !shortcut.isEmpty {
                Text(shortcut)
                    .fixedSize()
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: ArchMetrics.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ArchMetrics.rowRadius, style: .continuous)
                .fill(isHighlighted ? hoverFill : action.isChecked ? hoverFill.opacity(0.5) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: ArchMetrics.rowRadius, style: .continuous))
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if viewModel.hover(action.id) { viewModel.onHoverNonSubmenu() }
            case .ended:
                if viewModel.highlightedID == action.id { viewModel.highlightedID = nil }
            }
        }
        .animation(reduceMotion ? nil : ArchMetrics.hover, value: isHighlighted)
        .help(action.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(action.isChecked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { viewModel.onTriggerAction(action.action) }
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
                .font(theme.appearance?.uiFont(size: 13, role: .label) ?? .system(size: 13, weight: .medium))
                .foregroundStyle(theme.primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 14)

            Image(systemName: "chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.secondaryTextColor)
        }
        .padding(.horizontal, 10)
        .frame(height: ArchMetrics.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ArchMetrics.rowRadius, style: .continuous)
                .fill(isHighlighted ? theme.hoverFillColor : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: ArchMetrics.rowRadius, style: .continuous))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Self.coordinateSpaceName))
        } action: { rect in
            viewModel.rowFrames[id] = rect
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                guard viewModel.hover(id) else { return }
                let rect = viewModel.rowFrames[id] ?? CGRect(x: 0, y: 0, width: viewModel.minWidth, height: 28)
                viewModel.onHoverSubmenu(id, items, rect)
            case .ended:
                if viewModel.highlightedID == id && viewModel.openSubmenuID != id {
                    viewModel.highlightedID = nil
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            viewModel.highlightedID = id
            viewModel.openHighlightedSubmenu()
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

struct MenuVibrancyBackdrop: NSViewRepresentable {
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
