import Testing
@testable import ArchCore

@Suite("AdjustmentSlider")
struct AdjustmentSliderTests {
    @Test("スライダーの位置は 5% 刻みに揃い、範囲を超えない", arguments: [
        (-0.5, 50.0), (0.0, 50.0), (0.471, 95.0), (0.5, 100.0), (0.512, 100.0), (1.0, 150.0), (2.0, 150.0),
    ])
    func snapsToStep(fraction: Double, expected: Double) {
        #expect(AdjustmentSlider.snapped(fraction: fraction, in: 50...150, step: 5) == expected)
    }

    @Test("以前の 1% 刻みの値は、押した向きの次の刻みへ揃う", arguments: [
        (97.0, 1.0, 100.0), (97.0, -1.0, 95.0), (100.0, 1.0, 105.0), (150.0, 1.0, 150.0), (50.0, -1.0, 50.0),
    ])
    func buttonMovesToNextStep(value: Double, direction: Double, expected: Double) {
        #expect(AdjustmentButton.target(from: value, in: 50...150, step: 5, direction: direction) == expected)
    }
}
