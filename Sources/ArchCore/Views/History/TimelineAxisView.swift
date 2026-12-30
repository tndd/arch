import SwiftUI

/// タイムライン軸上のノード種別 (#160)。
/// 複数要素を含む束ノードは塗りつぶし点 (`●`)、単一要素および展開された子要素は完全透過の中抜きリング (`○`) で描画する。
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

/// 破線縦軸用の最小ベクター Shape（`Canvas` のオフスクリーンバッキングストアを不要にする、#157）。
private struct VerticalAxisLineShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

/// 履歴・アクティビティ共通のタイムライン縦軸＋ノード描画ビュー (#157, #160)。
/// `GeometryReader` / `Canvas` / `.shadow()` / `maskColor` 塗りを一切使わず、
/// 上下コネクタをノード外周で止める軽量 SwiftUI 構造により、背景グラデーションが完全に透ける中抜きリングを実現する。
internal struct TimelineAxisColumnView: View {
    let width: CGFloat
    let nodeKind: TimelineNodeKind
    let nodeRGBA: RGBAColor
    let topConnector: HistoryTimelineConnectorStyle
    let bottomConnector: HistoryTimelineConnectorStyle
    let topConnectorColor: RGBAColor
    let bottomConnectorColor: RGBAColor
    let topConnectorNeedsGradient: Bool
    let bottomConnectorNeedsGradient: Bool
    /// `nil` の場合は縦方向中央にノードを配置する。
    var nodeCenterY: CGFloat? = nil

    private var nodeDiameter: CGFloat {
        switch nodeKind {
        case .bundle: return TimelineNodeMetrics.bundleDiameter
        case .single: return TimelineNodeMetrics.singleDiameter
        case .bundledChild: return TimelineNodeMetrics.childDiameter
        }
    }

    var body: some View {
        let d = nodeDiameter

        VStack(spacing: 0) {
            if let centerY = nodeCenterY {
                topSegmentView
                    .frame(height: max(0, centerY - d * 0.5))
            } else {
                topSegmentView
                    .frame(maxHeight: .infinity)
            }

            nodeView
                .frame(width: d, height: d)

            bottomSegmentView
                .frame(maxHeight: .infinity)
        }
        .frame(width: width)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var topSegmentView: some View {
        if topConnector == .none {
            Color.clear.frame(width: TimelineNodeMetrics.solidLineWidth)
        } else {
            let topShape: TimelineGradientShape = (topConnector == .solid && topConnectorNeedsGradient)
                ? .sharpFromTopEdge
                : .uniform
            let topEdgeColor = (topShape == .sharpFromTopEdge)
                ? topConnectorColor.blended(with: nodeRGBA, fraction: 0.5)
                : (topConnector == .dashed ? topConnectorColor : nodeRGBA)
            let bottomEndColor = (topConnector == .dashed) ? topConnectorColor : nodeRGBA

            HistoryTimelineSegmentLine(
                style: topConnector,
                topRGBA: topEdgeColor,
                bottomRGBA: bottomEndColor,
                transitionShape: topShape
            )
        }
    }

    @ViewBuilder
    private var bottomSegmentView: some View {
        if bottomConnector == .none {
            Color.clear.frame(width: TimelineNodeMetrics.solidLineWidth)
        } else {
            let bottomShape: TimelineGradientShape = (bottomConnector == .solid && bottomConnectorNeedsGradient)
                ? .sharpToBottomEdge
                : .uniform
            let topStartColor = (bottomConnector == .dashed) ? bottomConnectorColor : nodeRGBA
            let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                ? nodeRGBA.blended(with: bottomConnectorColor, fraction: 0.5)
                : (bottomConnector == .dashed ? bottomConnectorColor : nodeRGBA)

            HistoryTimelineSegmentLine(
                style: bottomConnector,
                topRGBA: topStartColor,
                bottomRGBA: bottomEdgeColor,
                transitionShape: bottomShape
            )
        }
    }

    @ViewBuilder
    private var nodeView: some View {
        switch nodeKind {
        case .bundle:
            Circle()
                .fill(nodeRGBA.color)
        case .single:
            Circle()
                .strokeBorder(nodeRGBA.color, lineWidth: TimelineNodeMetrics.singleStrokeWidth)
        case .bundledChild:
            Circle()
                .strokeBorder(nodeRGBA.color.opacity(0.86), lineWidth: TimelineNodeMetrics.childStrokeWidth)
        }
    }
}

/// 日付ヘッダー等を通り抜ける単一セグメント描画（`Canvas` 不使用の軽量実装）。
internal struct HistoryTimelineSegmentLine: View {
    let style: HistoryTimelineConnectorStyle
    let topRGBA: RGBAColor
    let bottomRGBA: RGBAColor
    let transitionShape: TimelineGradientShape

    var body: some View {
        let opacity: Double = (style == .dashed) ? 0.55 : 0.84
        let topColor = topRGBA.color.opacity(opacity)
        let bottomColor = bottomRGBA.color.opacity(opacity)

        switch style {
        case .none:
            Color.clear.frame(width: TimelineNodeMetrics.solidLineWidth)
        case .dashed:
            VerticalAxisLineShape()
                .stroke(
                    topColor,
                    style: StrokeStyle(
                        lineWidth: TimelineNodeMetrics.dashedLineWidth,
                        lineCap: .round,
                        dash: [3.5, 4.0]
                    )
                )
                .frame(width: TimelineNodeMetrics.dashedLineWidth)
                .allowsHitTesting(false)
        case .solid:
            if transitionShape == .uniform || topRGBA == bottomRGBA {
                Rectangle()
                    .fill(topColor)
                    .frame(width: TimelineNodeMetrics.solidLineWidth)
                    .allowsHitTesting(false)
            } else {
                Rectangle()
                    .fill(
                        LinearGradient(
                            stops: Self.gradientStops(top: topColor, bottom: bottomColor, shape: transitionShape),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: TimelineNodeMetrics.solidLineWidth)
                    .allowsHitTesting(false)
            }
        }
    }

    private static func gradientStops(
        top: Color,
        bottom: Color,
        shape: TimelineGradientShape
    ) -> [Gradient.Stop] {
        switch shape {
        case .sharpToBottomEdge:
            return [
                .init(color: top, location: 0.0),
                .init(color: top, location: 0.66),
                .init(color: bottom, location: 1.0)
            ]
        case .sharpFromTopEdge:
            return [
                .init(color: top, location: 0.0),
                .init(color: bottom, location: 0.34),
                .init(color: bottom, location: 1.0)
            ]
        case .sharpCenter:
            return [
                .init(color: top, location: 0.0),
                .init(color: top, location: 0.34),
                .init(color: bottom, location: 0.66),
                .init(color: bottom, location: 1.0)
            ]
        case .uniform:
            return [
                .init(color: top, location: 0.0),
                .init(color: bottom, location: 1.0)
            ]
        }
    }
}
