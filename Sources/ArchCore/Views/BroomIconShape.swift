import SwiftUI

/// Material Design Icons の broom (Apache-2.0)。SVG の座標を SwiftUI Path に変換。
/// https://pictogrammers.com/library/mdi/icon/broom/
internal struct BroomIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 19.36, y: 2.72))
        path.addLine(to: CGPoint(x: 20.78, y: 4.14))
        path.addLine(to: CGPoint(x: 15.06, y: 9.85))
        path.addCurve(to: CGPoint(x: 15.38, y: 14.44),
                      control1: CGPoint(x: 16.13, y: 11.39), control2: CGPoint(x: 16.28, y: 13.24))
        path.addLine(to: CGPoint(x: 9.06, y: 8.12))
        path.addCurve(to: CGPoint(x: 13.65, y: 8.44),
                      control1: CGPoint(x: 10.26, y: 7.22), control2: CGPoint(x: 12.11, y: 7.37))
        path.closeSubpath()

        path.move(to: CGPoint(x: 5.93, y: 17.57))
        path.addCurve(to: CGPoint(x: 2.35, y: 10.92),
                      control1: CGPoint(x: 3.92, y: 15.56), control2: CGPoint(x: 2.69, y: 13.16))
        path.addLine(to: CGPoint(x: 7.23, y: 8.83))
        path.addLine(to: CGPoint(x: 14.67, y: 16.27))
        path.addLine(to: CGPoint(x: 12.58, y: 21.15))
        path.addCurve(to: CGPoint(x: 5.93, y: 17.57),
                      control1: CGPoint(x: 10.34, y: 20.81), control2: CGPoint(x: 7.94, y: 19.58))
        path.closeSubpath()

        return path.applying(
            CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        )
    }
}
