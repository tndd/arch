import SwiftUI

/// 太いバーと縦長のつまみ（Dark Reader 風）の両端に増減ボタンを置いた調整欄。
/// 値はスライダーの線の上に小さく表示する。ドラッグ中は表示だけを動かし、離した時点で確定する。
struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    var unit = "%"
    @State private var draft: Double?

    private static let buttonWidth: CGFloat = 38
    private static let spacing: CGFloat = 7

    private var shown: Double { draft ?? value }
    private var valueText: String { "\(Int(shown.rounded()))\(unit)" }

    var body: some View {
        VStack(spacing: 2) {
            HStack(alignment: .lastTextBaseline) {
                Text(title)
                    .font(.system(size: 12))
                Spacer()
                Text(valueText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, Self.buttonWidth + Self.spacing)
            }
            .accessibilityHidden(true)

            HStack(spacing: Self.spacing) {
                AdjustmentButton(value: $value, in: bounds, step: step, direction: -1)
                    .frame(width: Self.buttonWidth)
                    .accessibilityLabel(L10n.tr("\(title)を減らす"))
                track
                AdjustmentButton(value: $value, in: bounds, step: step, direction: 1)
                    .frame(width: Self.buttonWidth)
                    .accessibilityLabel(L10n.tr("\(title)を増やす"))
            }
            .buttonStyle(PanelButtonStyle(compact: true))
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let thumbWidth: CGFloat = 8
            let travel = max(1, proxy.size.width - thumbWidth)
            let fraction = (shown - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound)
            let x = travel * min(1, max(0, fraction))
            let isDragging = draft != nil

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 10)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: x + thumbWidth / 2, height: 10)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: isDragging ? 3 : 1)
                    .frame(width: thumbWidth, height: isDragging ? 24 : 20)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { draft = value(at: ($0.location.x - thumbWidth / 2) / travel) }
                    .onEnded {
                        let result = value(at: ($0.location.x - thumbWidth / 2) / travel)
                        draft = nil
                        if result != value { value = result }
                    }
            )
        }
        .frame(height: 24)
        .accessibilityRepresentation {
            Slider(value: $value, in: bounds, step: step) { Text(title) }
                .accessibilityValue(valueText)
        }
    }

    private func value(at fraction: CGFloat) -> Double {
        Self.snapped(fraction: Double(fraction), in: bounds, step: step)
    }

    /// 0...1 の位置を、範囲内で刻みに揃えた値へ変換する。
    nonisolated static func snapped(fraction: Double, in bounds: ClosedRange<Double>, step: Double) -> Double {
        let raw = bounds.lowerBound + min(1, max(0, fraction)) * (bounds.upperBound - bounds.lowerBound)
        return min(bounds.upperBound, max(bounds.lowerBound, (raw / step).rounded() * step))
    }
}
