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
            AdjustmentButton(value: $value, in: bounds, step: step, direction: -1)
            AdjustmentButton(value: $value, in: bounds, step: step, direction: 1)
        }
        .buttonStyle(PanelButtonStyle(compact: true))
    }
}

/// 値を 1 段だけ動かすボタン。刻みから外れた値は、押した向きの次の刻みへ揃える。
struct AdjustmentButton: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    let direction: Double

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double, direction: Double) {
        _value = value
        self.bounds = bounds
        self.step = step
        self.direction = direction
    }

    var body: some View {
        let target = Self.target(from: value, in: bounds, step: step, direction: direction)
        Button { value = target } label: {
            Image(systemName: direction > 0 ? "plus" : "minus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 14)
        }
        .disabled(abs(value - target) < 0.00001)
        .accessibilityLabel(direction > 0 ? L10n.tr("増やす") : L10n.tr("減らす"))
    }

    nonisolated static func target(from value: Double, in bounds: ClosedRange<Double>, step: Double, direction: Double) -> Double {
        let next = direction > 0 ? floor(value / step + 0.00001) + 1 : ceil(value / step - 0.00001) - 1
        return min(bounds.upperBound, max(bounds.lowerBound, next * step))
    }
}

/// アプリ全体のポップオーバー・パネルで統一して使うボタン。
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    var cornerRadius: CGFloat = ArchMetrics.rowRadius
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            .animation(reduceMotion ? nil : ArchMetrics.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// ポップオーバー・設定パネル内で OS 標準 NSSegmentedControl の代わりに使う独自ピル型セグメント。
struct PanelSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var symbol: ((Option) -> String)?
    /// 文字を出さずアイコンだけにする。名前は読み上げとツールチップで伝える。
    var iconOnly = false
    var compact: Bool = false
    /// 選択中を目立たせたい項目。青地に白で示す。
    var emphasized: (Option) -> Bool = { _ in false }

    @Namespace private var selectionPill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hoveredID: Option.ID?

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: compact ? 7 : 8, style: .continuous)
        let pillShape = RoundedRectangle(cornerRadius: compact ? 5.5 : 6, style: .continuous)

        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                let isHovered = (hoveredID == option.id)
                Button {
                    withAnimation(reduceMotion ? nil : ArchMetrics.transition) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let symbol {
                            Image(systemName: symbol(option))
                        }
                        if !iconOnly {
                            Text(title(option))
                        }
                    }
                        .font(.system(size: compact ? 11 : 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(!isSelected ? Color.secondary : emphasized(option) ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 22 : 24)
                        .padding(.horizontal, compact ? 6 : 8)
                        .background {
                            if isSelected, emphasized(option) {
                                pillShape.fill(Color.accentColor)
                            } else if isSelected {
                                ArchSelectionPill(namespace: selectionPill)
                            } else if isHovered {
                                pillShape.fill(Color.primary.opacity(0.06))
                            }
                        }
                        .contentShape(pillShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .help(iconOnly ? title(option) : "")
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
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// ポップオーバー内で OS 標準トグル／チェックボックスの代わりに使う統一スイッチ。
struct PanelToggleSwitch: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isOn: Bool
    var tint: Color = .green
    var accessibilityLabel: String = ""

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.82)) {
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
        .accessibilityValue(isOn ? L10n.tr("オン") : L10n.tr("オフ"))
    }
}

struct PanelDropdownMenuButton: View {
    let store: BrowserStore
    let title: String
    let options: [(value: String, title: String)]
    @Binding var selection: String
    var helpText: String = ""

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        ArchMenu(store: store, entries: { ThemedContextMenuEntry.choices(options, selection: $selection) }) { _ in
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
        }
        .contentShape(shape)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}
