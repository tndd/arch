import AppKit
import SwiftUI

enum ArchMetrics {
    static let menuRadius: CGFloat = 14
    static let rowRadius: CGFloat = 8
    static let controlRadius: CGFloat = 10
    static let rowHeight: CGFloat = 30
    static let menuInset: CGFloat = 5
    static let hover = Animation.easeOut(duration: 0.10)
    static let transition = Animation.easeInOut(duration: 0.16)
}

struct ArchGlassSurface: View {
    let theme: ThemedContextMenuTheme
    var panel = false
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        ZStack {
            if opaque {
                Color(nsColor: .windowBackgroundColor)
            } else if !panel {
                MenuVibrancyBackdrop(isDark: theme.isDark)
            }
            LinearGradient(colors: [theme.backgroundTopColor, theme.backgroundBottomColor],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(panel ? 0.22 : 1)
        }
        .allowsHitTesting(false)
    }
}

struct ArchSelectionPill: View {
    let namespace: Namespace.ID
    var tint: Color = .primary

    var body: some View {
        RoundedRectangle(cornerRadius: ArchMetrics.rowRadius, style: .continuous)
            .fill(tint.opacity(0.16))
            .matchedGeometryEffect(id: "selection", in: namespace)
    }
}

// レイアウトには参加せず、ボタンの実際の表示位置だけを参照する。
final class PanelMenuTriggerNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class MenuLocation {
    weak var view: PanelMenuTriggerNSView?
}

private struct MenuAnchor: NSViewRepresentable {
    let location: MenuLocation
    func makeNSView(context: Context) -> PanelMenuTriggerNSView {
        let view = PanelMenuTriggerNSView()
        location.view = view
        return view
    }
    func updateNSView(_ nsView: PanelMenuTriggerNSView, context: Context) {}
}

struct ArchMenu<Label: View>: View {
    let store: BrowserStore
    let entries: () -> [ThemedContextMenuEntry]
    @ViewBuilder let label: (Bool) -> Label
    @State private var location = MenuLocation()
    @State private var open = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            guard let anchor = location.view, let window = anchor.window else { return }
            let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let presenter = ThemedContextMenuPresenter.shared
            presenter.show(entries: entries(), theme: .from(store: store),
                           atScreenPoint: CGPoint(x: rect.minX, y: rect.minY - 4),
                           anchorRect: rect, onDismiss: { open = false })
            open = presenter.isPresented
        } label: {
            label(open)
                .contentShape(Rectangle())
                .background(MenuAnchor(location: location))
                .background(Color.primary.opacity(open ? 0.13 : hovering ? 0.06 : 0),
                            in: RoundedRectangle(cornerRadius: ArchMetrics.rowRadius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : ArchMetrics.hover, value: hovering)
        .onDisappear {
            if open { ThemedContextMenuPresenter.shared.dismiss() }
        }
    }
}

extension ThemedContextMenuEntry {
    static func choices(_ options: [(value: String, title: String)], selection: Binding<String>) -> [Self] {
        options.map { option in
            .item(option.title, isChecked: selection.wrappedValue == option.value) {
                selection.wrappedValue = option.value
            }
        }
    }
}
