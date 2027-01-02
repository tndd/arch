import AppKit
import SwiftUI

/// ストックとグリッドのアイコン (#214)。
/// 2 つを同じ大きさの正方形の枠にそろえ、解除用の斜線も付けるため、SF Symbols を使わず自前で描く。
/// SF Symbols の `rectangle.grid.1x2` は `square.grid.2x2` より約 17% 横に広い。
enum ArchSymbol: String, CaseIterable {
    case stock = "arch.stock"
    case stockRemove = "arch.stock.slash"
    case grid = "arch.grid"
    case gridRemove = "arch.grid.slash"

    private var isGrid: Bool { self == .grid || self == .gridRemove }
    private var isSlashed: Bool { self == .stockRemove || self == .gridRemove }

    /// `pointSize` の SF Symbols と並ぶ大きさのテンプレート画像。斜線の有無で画像の大きさは変えない。
    func image(pointSize: CGFloat) -> NSImage {
        let side = pointSize * 12 / 13
        let overhang = side * 0.14
        let canvas = side + overhang * 2
        let lineWidth = side * 1.15 / 12
        let gap = side * 1.5 / 12
        let radius = side * 0.8 / 12
        let isGrid = isGrid
        let isSlashed = isSlashed

        let image = NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { _ in
            NSColor.black.setStroke()
            let cell = (side - gap) / 2
            let columns: [(x: CGFloat, width: CGFloat)] = isGrid
                ? [(overhang, cell), (overhang + cell + gap, cell)]
                : [(overhang, side)]
            for row in 0..<2 {
                for column in columns {
                    let rect = NSRect(x: column.x, y: overhang + CGFloat(row) * (cell + gap), width: column.width, height: cell)
                    let path = NSBezierPath(
                        roundedRect: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
                        xRadius: radius,
                        yRadius: radius
                    )
                    path.lineWidth = lineWidth
                    path.stroke()
                }
            }
            if isSlashed, let context = NSGraphicsContext.current {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: lineWidth, y: canvas - lineWidth))
                slash.line(to: NSPoint(x: canvas - lineWidth, y: lineWidth))
                slash.lineCapStyle = .round
                // 斜線の両脇を抜いて、下の図形と混ざらないようにする。
                context.compositingOperation = .destinationOut
                slash.lineWidth = lineWidth * 3
                slash.stroke()
                context.compositingOperation = .sourceOver
                slash.lineWidth = lineWidth
                slash.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// SF Symbols 名と `ArchSymbol` 名のどちらでも描けるアイコン。色は `foregroundStyle` に従う。
struct ArchSymbolImage: View {
    let name: String
    let pointSize: CGFloat
    var weight: Font.Weight = .regular

    var body: some View {
        if let symbol = ArchSymbol(rawValue: name) {
            Image(nsImage: symbol.image(pointSize: pointSize))
                .renderingMode(.template)
        } else {
            Image(systemName: name)
                .font(.system(size: pointSize, weight: weight))
        }
    }
}
