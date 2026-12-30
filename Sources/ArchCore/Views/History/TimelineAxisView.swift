import SwiftUI

/// タイムライン軸上のノード種別 (#160)。
/// 複数要素を含む束ノードは塗りつぶし点 (`●`)、単一要素および展開された子要素は中抜きリング (`⚪︎`) で描画する。
public enum TimelineNodeKind: Equatable, Sendable {
    case bundle
    case single
    case bundledChild
}

/// タイムラインノードのジオメトリ仕様（案 C: やや太め、#160）。
public enum TimelineNodeMetrics {
    public static let bundleDiameter: CGFloat = 10.5
    public static let singleDiameter: CGFloat = 10.5
    public static let singleStrokeWidth: CGFloat = 2.6
    public static let childDiameter: CGFloat = 8.0
    public static let childStrokeWidth: CGFloat = 2.0
    public static let solidLineWidth: CGFloat = 1.7
    public static let dashedLineWidth: CGFloat = 1.5
}

internal enum TimelineGradientShape {
    case uniform
    /// Holds `topRGBA` until near the bottom tip (0.66), then transitions sharply to `bottomRGBA`.
    case sharpToBottomEdge
    /// Transitions sharply from `topRGBA` at the top tip (0.0 -> 0.34), then holds `bottomRGBA`.
    case sharpFromTopEdge
    /// Holds `topRGBA` -> sharp transition around center (0.34 -> 0.66) -> holds `bottomRGBA`.
    case sharpCenter
}

/// 履歴・アクティビティ共通のタイムライン縦軸＋ノード描画ビュー (#157, #160)。
/// `GeometryReader` や複数 `Canvas`・オフスクリーン `.shadow()` を使わず、単一 `Canvas` で
/// 上下コネクタ（実線／シャープグラデーション／10分以上破線）とノードを1パスで描画する。
internal struct TimelineAxisColumnView: View {
    let width: CGFloat
    let nodeKind: TimelineNodeKind
    let nodeRGBA: RGBAColor
    let maskColor: Color
    let topConnector: HistoryTimelineConnectorStyle
    let bottomConnector: HistoryTimelineConnectorStyle
    let topConnectorColor: RGBAColor
    let bottomConnectorColor: RGBAColor
    let topConnectorNeedsGradient: Bool
    let bottomConnectorNeedsGradient: Bool
    /// `nil` の場合は縦方向中央 (`size.height * 0.5`) にノードを配置する。
    var nodeCenterY: CGFloat? = nil

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            let midX = size.width * 0.5
            let midY = min(size.height, max(0, nodeCenterY ?? (size.height * 0.5)))

            // 1. 上側コネクタ
            if topConnector != .none, midY > 0 {
                let topShape: TimelineGradientShape = (topConnector == .solid && topConnectorNeedsGradient)
                    ? .sharpFromTopEdge
                    : .uniform
                let topEdgeColor = (topShape == .sharpFromTopEdge)
                    ? topConnectorColor.blended(with: nodeRGBA, fraction: 0.5)
                    : (topConnector == .dashed ? topConnectorColor : nodeRGBA)
                let bottomEndColor = (topConnector == .dashed) ? topConnectorColor : nodeRGBA

                Self.drawSegment(
                    in: &context,
                    x: midX,
                    startY: 0,
                    endY: midY,
                    style: topConnector,
                    topRGBA: topEdgeColor,
                    bottomRGBA: bottomEndColor,
                    transitionShape: topShape
                )
            }

            // 2. 下側コネクタ
            if bottomConnector != .none, size.height > midY {
                let bottomShape: TimelineGradientShape = (bottomConnector == .solid && bottomConnectorNeedsGradient)
                    ? .sharpToBottomEdge
                    : .uniform
                let topStartColor = (bottomConnector == .dashed) ? bottomConnectorColor : nodeRGBA
                let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                    ? nodeRGBA.blended(with: bottomConnectorColor, fraction: 0.5)
                    : (bottomConnector == .dashed ? bottomConnectorColor : nodeRGBA)

                Self.drawSegment(
                    in: &context,
                    x: midX,
                    startY: midY,
                    endY: size.height,
                    style: bottomConnector,
                    topRGBA: topStartColor,
                    bottomRGBA: bottomEdgeColor,
                    transitionShape: bottomShape
                )
            }

            // 3. ノード本体（複数要素 = 塗りつぶし点 ●、単一／展開子 = 背景マスク付き中抜きリング ⚪︎）
            let center = CGPoint(x: midX, y: midY)
            switch nodeKind {
            case .bundle:
                let d = TimelineNodeMetrics.bundleDiameter
                let rect = CGRect(x: center.x - d * 0.5, y: center.y - d * 0.5, width: d, height: d)
                context.fill(Path(ellipseIn: rect), with: .color(nodeRGBA.color))

            case .single:
                let d = TimelineNodeMetrics.singleDiameter
                let lw = TimelineNodeMetrics.singleStrokeWidth
                let outerRect = CGRect(x: center.x - d * 0.5, y: center.y - d * 0.5, width: d, height: d)
                // 背景色で中をマスクし、後ろの縦軸線が丸の中を貫通しないようにする
                context.fill(Path(ellipseIn: outerRect), with: .color(maskColor))
                let strokeRect = outerRect.insetBy(dx: lw * 0.5, dy: lw * 0.5)
                context.stroke(
                    Path(ellipseIn: strokeRect),
                    with: .color(nodeRGBA.color),
                    style: StrokeStyle(lineWidth: lw)
                )

            case .bundledChild:
                let d = TimelineNodeMetrics.childDiameter
                let lw = TimelineNodeMetrics.childStrokeWidth
                let outerRect = CGRect(x: center.x - d * 0.5, y: center.y - d * 0.5, width: d, height: d)
                context.fill(Path(ellipseIn: outerRect), with: .color(maskColor))
                let strokeRect = outerRect.insetBy(dx: lw * 0.5, dy: lw * 0.5)
                context.stroke(
                    Path(ellipseIn: strokeRect),
                    with: .color(nodeRGBA.color.opacity(0.86)),
                    style: StrokeStyle(lineWidth: lw)
                )
            }
        }
        .frame(width: width)
        .allowsHitTesting(false)
    }

    static func drawSegment(
        in context: inout GraphicsContext,
        x: CGFloat,
        startY: CGFloat,
        endY: CGFloat,
        style: HistoryTimelineConnectorStyle,
        topRGBA: RGBAColor,
        bottomRGBA: RGBAColor,
        transitionShape: TimelineGradientShape
    ) {
        guard style != .none, endY > startY else { return }

        var path = Path()
        path.move(to: CGPoint(x: x, y: startY))
        path.addLine(to: CGPoint(x: x, y: endY))

        let opacity: Double = (style == .dashed) ? 0.55 : 0.84
        let topColor = topRGBA.color.opacity(opacity)
        let bottomColor = bottomRGBA.color.opacity(opacity)

        let strokeStyle: StrokeStyle
        switch style {
        case .solid:
            strokeStyle = StrokeStyle(lineWidth: TimelineNodeMetrics.solidLineWidth, lineCap: .butt)
        case .dashed:
            strokeStyle = StrokeStyle(lineWidth: TimelineNodeMetrics.dashedLineWidth, lineCap: .round, dash: [3.5, 4.0])
        case .none:
            return
        }

        let shading: GraphicsContext.Shading
        if style == .dashed || transitionShape == .uniform || topRGBA == bottomRGBA {
            shading = .color(topColor)
        } else {
            let stops: [Gradient.Stop]
            switch transitionShape {
            case .sharpToBottomEdge:
                stops = [
                    .init(color: topColor, location: 0.0),
                    .init(color: topColor, location: 0.66),
                    .init(color: bottomColor, location: 1.0)
                ]
            case .sharpFromTopEdge:
                stops = [
                    .init(color: topColor, location: 0.0),
                    .init(color: bottomColor, location: 0.34),
                    .init(color: bottomColor, location: 1.0)
                ]
            case .sharpCenter:
                stops = [
                    .init(color: topColor, location: 0.0),
                    .init(color: topColor, location: 0.34),
                    .init(color: bottomColor, location: 0.66),
                    .init(color: bottomColor, location: 1.0)
                ]
            case .uniform:
                stops = [.init(color: topColor, location: 0.0), .init(color: bottomColor, location: 1.0)]
            }

            shading = .linearGradient(
                Gradient(stops: stops),
                startPoint: CGPoint(x: x, y: startY),
                endPoint: CGPoint(x: x, y: endY)
            )
        }

        context.stroke(path, with: shading, style: strokeStyle)
    }
}

/// 日付ヘッダー等を通り抜ける単一セグメント描画。
internal struct HistoryTimelineSegmentLine: View {
    let style: HistoryTimelineConnectorStyle
    let topRGBA: RGBAColor
    let bottomRGBA: RGBAColor
    let transitionShape: TimelineGradientShape

    var body: some View {
        Canvas { context, size in
            TimelineAxisColumnView.drawSegment(
                in: &context,
                x: size.width * 0.5,
                startY: 0,
                endY: size.height,
                style: style,
                topRGBA: topRGBA,
                bottomRGBA: bottomRGBA,
                transitionShape: transitionShape
            )
        }
        .allowsHitTesting(false)
    }
}
