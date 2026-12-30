import AppKit
import SwiftUI

struct AdjustmentButtons: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double) {
        _value = value
        self.bounds = bounds
        self.step = step
    }

    var body: some View {
        HStack(spacing: 4) {
            adjustment(-1, icon: "minus", label: "減らす")
            adjustment(1, icon: "plus", label: "増やす")
        }
        .buttonStyle(PanelButtonStyle(compact: true))
    }

    private func adjustment(_ direction: Double, icon: String, label: String) -> some View {
        let next = direction > 0 ? floor(value / step + 0.00001) + 1 : ceil(value / step - 0.00001) - 1
        let target = min(bounds.upperBound, max(bounds.lowerBound, next * step))
        return Button { value = target } label: {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 14)
        }
        .disabled(abs(value - target) < 0.00001)
        .accessibilityLabel(label)
    }
}

/// アプリ全体のポップオーバー・パネルで統一して使うボタン。
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    var cornerRadius: CGFloat = 7
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        PanelButtonBody(
            configuration: configuration,
            prominent: prominent,
            compact: compact,
            cornerRadius: cornerRadius,
            enabled: enabled
        )
    }
}

private struct PanelButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    let compact: Bool
    let cornerRadius: CGFloat
    let enabled: Bool
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fill: Color = {
            if prominent {
                if configuration.isPressed { return Color.accentColor.opacity(0.82) }
                return isHovered ? Color.accentColor.opacity(0.92) : Color.accentColor
            }
            if configuration.isPressed { return Color.primary.opacity(0.16) }
            return Color.primary.opacity(isHovered ? 0.12 : 0.075)
        }()

        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: prominent ? .semibold : .medium))
            .padding(.horizontal, compact ? 8 : 10)
            .frame(minWidth: compact ? 26 : 30, minHeight: compact ? 26 : 28)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(fill, in: shape)
            .overlay(
                shape.strokeBorder(
                    prominent ? Color.white.opacity(0.14) : Color.primary.opacity(isHovered ? 0.16 : 0.09),
                    lineWidth: 0.5
                )
            )
            .contentShape(shape)
            .opacity(enabled ? 1.0 : 0.4)
            .onHover { isHovered = $0 }
    }
}

/// ポップオーバー・設定パネル内で OS 標準 NSSegmentedControl の代わりに使う独自ピル型セグメント。
struct PanelSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var compact: Bool = false

    @State private var hoveredID: Option.ID?

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: compact ? 7 : 8, style: .continuous)
        let pillShape = RoundedRectangle(cornerRadius: compact ? 5.5 : 6, style: .continuous)

        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                let isHovered = (hoveredID == option.id)
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: compact ? 11 : 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 22 : 24)
                        .padding(.horizontal, compact ? 6 : 8)
                        .background(
                            isSelected
                                ? Color.primary.opacity(0.15)
                                : (isHovered ? Color.primary.opacity(0.06) : Color.clear),
                            in: pillShape
                        )
                        .contentShape(pillShape)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredID = hovering ? option.id : (hoveredID == option.id ? nil : hoveredID)
                }
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: trackShape)
        .overlay(
            trackShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

/// ポップオーバー内で OS 標準トグル／チェックボックスの代わりに使う統一スイッチ。
struct PanelToggleSwitch: View {
    @Binding var isOn: Bool
    var tint: Color = .green
    var accessibilityLabel: String = ""

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.82)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? tint.opacity(isHovered ? 0.92 : 0.85) : Color.primary.opacity(isHovered ? 0.20 : 0.14))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isOn ? tint.opacity(0.35) : Color.primary.opacity(0.12),
                                lineWidth: 0.5
                            )
                    )

                Circle()
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 0, y: 0.8)
                    .padding(2)
            }
            .frame(width: 36, height: 20)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.4)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "オン" : "オフ")
    }
}

/// OS 標準 NSPopUpButton を使わず、独自ピル外観からネイティブ NSMenu を開くコンパクトセレクタ。
struct PanelDropdownMenuButton: View {
    let title: String
    let options: [(value: String, title: String)]
    @Binding var selection: String
    var helpText: String = ""

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Color.primary.opacity(isHovered ? 0.12 : 0.075), in: shape)
        .overlay(
            shape.strokeBorder(Color.primary.opacity(isHovered ? 0.16 : 0.09), lineWidth: 0.5)
        )
        .overlay {
            // NSViewRepresentable を overlay 側に置くことで、NSPopover リサイズ時の余剰高さで
            // ボタン自体が縦に引き伸ばされるレイアウト崩れを防ぐ (#142)。
            PanelMenuTriggerView(
                options: options,
                selectedValue: selection,
                onSelect: { selection = $0 }
            )
        }
        .contentShape(shape)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

private struct PanelMenuTriggerView: NSViewRepresentable {
    let options: [(value: String, title: String)]
    let selectedValue: String
    let onSelect: (String) -> Void

    func makeNSView(context: Context) -> PanelMenuTriggerNSView {
        let view = PanelMenuTriggerNSView()
        view.options = options
        view.selectedValue = selectedValue
        view.onSelect = onSelect
        return view
    }

    func updateNSView(_ nsView: PanelMenuTriggerNSView, context: Context) {
        nsView.options = options
        nsView.selectedValue = selectedValue
        nsView.onSelect = onSelect
    }
}

internal final class PanelMenuTriggerNSView: NSView {
    var options: [(value: String, title: String)] = []
    var selectedValue: String = ""
    var onSelect: ((String) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let menu = NSMenu()
        for option in options {
            let item = NSMenuItem(
                title: option.title,
                action: #selector(selectItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = option.value
            item.state = (option.value == selectedValue) ? .on : .off
            menu.addItem(item)
        }
        menu.minimumWidth = max(bounds.width, 148)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
    }

    @objc private func selectItem(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? String {
            onSelect?(value)
        }
    }
}
