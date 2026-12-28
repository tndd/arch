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
        .buttonStyle(PanelButtonStyle())
    }

    private func adjustment(_ direction: Double, icon: String, label: String) -> some View {
        let next = direction > 0 ? floor(value / step + 0.00001) + 1 : ceil(value / step - 0.00001) - 1
        let target = min(bounds.upperBound, max(bounds.lowerBound, next * step))
        return Button { value = target } label: {
            Image(systemName: icon).frame(width: 24)
        }
        .disabled(abs(value - target) < 0.00001)
        .accessibilityLabel(label)
    }
}

struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 7)
            .frame(minWidth: 30, minHeight: 28)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(prominent ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.07),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.38)
    }
}
