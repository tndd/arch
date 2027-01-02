import AppKit
import SwiftUI

internal struct SidebarRowState: Equatable {
    /// フローの行の並び。
    var flowIDs: [UUID]
    var selectedID: UUID?
    /// ドラッグ中に空けている場所。
    var dropTarget: BrowserStore.SidebarTabDropTarget?
}

/// フローの行が増減した時に残りの行が詰まる動きと、選択の面が移る動き。
///
/// SwiftUI に動かさせると、終わるまで毎コマ、サイドバー全体の配置がやり直しになる。
/// 配置は一度で済ませ、元の位置からのずれだけを描画サーバーに戻させる。
@MainActor
internal struct SidebarRowSlide {
    private static let response: TimeInterval = 0.27
    private static let selectionResponse: TimeInterval = 0.2
    private static let insertedOffset: CGFloat = -10

    private let oldRows: [AnyHashable: CGRect]

    init(page: NSView) {
        oldRows = Self.rows(in: page)
    }

    /// 配置が済んだ後に呼ぶ。
    func run(in page: NSView, from old: SidebarRowState, to new: SidebarRowState) {
        let newRows = Self.rows(in: page)
        if old.dropTarget != new.dropTarget {
            slideRows(Array(newRows.keys), to: newRows, in: page)
        } else if old.flowIDs != new.flowIDs {
            slideRows(new.flowIDs, to: newRows, in: page)
        } else if let from = old.selectedID.flatMap({ oldRows[$0] }), let to = new.selectedID.flatMap({ newRows[$0] }) {
            slideSelection(from: from, to: to, in: page)
        }
    }

    /// 選択の面は、行と同じ大きさの層。
    private func slideSelection(from: CGRect, to: CGRect, in page: NSView) {
        guard let root = page.layer else { return }
        let motion = SidebarSwipeMotion(start: 1, velocity: 0, response: Self.selectionResponse)
        func visit(_ parent: CALayer) {
            for layer in parent.sublayers ?? [] where !layer.isHidden {
                let frame = page.convertFromLayer(layer.convert(layer.bounds, to: root))
                guard frame.isEmpty || frame.intersects(to) else { continue }
                if abs(frame.midY - to.midY) < 1, abs(frame.height - to.height) < 1, abs(frame.width - to.width) < 1 {
                    let offset = Self.shift(from.midY - to.midY, in: parent, page: page, root: root)
                    Self.move(layer, by: offset, motion: motion)
                } else {
                    visit(layer)
                }
            }
        }
        visit(root)
    }

    private static func shift(_ offset: CGFloat, in parent: CALayer, page: NSView, root: CALayer) -> CGFloat {
        parent.convert(page.convertToLayer(CGPoint(x: 0, y: offset)), from: root).y
            - parent.convert(page.convertToLayer(CGPoint.zero), from: root).y
    }

    /// 続けて動かした時は、前の動きに足し合わせる。
    private static func move(_ layer: CALayer, by offset: CGFloat, motion: SidebarSwipeMotion) {
        let animation = motion.animation("position.y", from: offset, to: 0, on: layer)
        animation.isAdditive = true
        animation.isRemovedOnCompletion = true
        layer.add(animation, forKey: "rowSlide-\(motion.began)")
    }

    private func slideRows(_ rowIDs: [AnyHashable], to newRows: [AnyHashable: CGRect], in page: NSView) {
        guard let root = page.layer else { return }
        var moves: [(rect: CGRect, offset: CGFloat, isNew: Bool)] = []
        for id in rowIDs {
            guard let new = newRows[id] else { continue }
            let offset = oldRows[id].map { $0.minY - new.minY } ?? Self.insertedOffset
            let isNew = oldRows[id] == nil
            if isNew || abs(offset) > 0.5 { moves.append((new, offset, isNew)) }
        }
        guard !moves.isEmpty else { return }
        let motion = SidebarSwipeMotion(start: 1, velocity: 0, response: Self.response)
        let area = moves.dropFirst().reduce(moves[0].rect) { $0.union($1.rect) }
        slide(sublayersOf: root, in: page, area: area, moves: moves, motion: motion)
    }

    private func slide(
        sublayersOf parent: CALayer, in page: NSView, area: CGRect,
        moves: [(rect: CGRect, offset: CGFloat, isNew: Bool)], motion: SidebarSwipeMotion
    ) {
        guard let root = page.layer else { return }
        for layer in parent.sublayers ?? [] where !layer.isHidden {
            let frame = page.convertFromLayer(layer.convert(layer.bounds, to: root))
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard !frame.isEmpty, let move = moves.first(where: {
                $0.rect.contains(center) && frame.height <= $0.rect.height + 24
            }) else {
                if frame.isEmpty || frame.intersects(area) {
                    slide(sublayersOf: layer, in: page, area: area, moves: moves, motion: motion)
                }
                continue
            }
            Self.move(layer, by: Self.shift(move.offset, in: parent, page: page, root: root), motion: motion)
            if move.isNew {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.duration = 0.18
                layer.add(fade, forKey: "rowFade")
            }
        }
    }

    private static func rows(in page: NSView) -> [AnyHashable: CGRect] {
        var result: [AnyHashable: CGRect] = [:]
        func visit(_ view: NSView) {
            let id: AnyHashable? = switch view {
            case let row as SidebarItemInteractionNSView: row.tabID.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(row))
            case is SidebarSlideMarkNSView: AnyHashable(ObjectIdentifier(view))
            default: nil
            }
            guard let id else { return view.subviews.forEach(visit) }
            result[id] = view.convert(view.bounds, to: page)
        }
        visit(page)
        return result
    }
}

/// タブでもフォルダでもない行（区切りと「新規タブ」）の位置の目印。
internal struct SidebarSlideMark: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarSlideMarkNSView { SidebarSlideMarkNSView() }
    func updateNSView(_ nsView: SidebarSlideMarkNSView, context: Context) {}
}

internal final class SidebarSlideMarkNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension SidebarItemInteractionNSView {
    /// 一覧の中の、タブの行すべて。
    static func forEachRow(in view: NSView, _ body: (UUID, NSView) -> Void) {
        if let row = view as? SidebarItemInteractionNSView {
            if let id = row.tabID { body(id, row) }
            return
        }
        for child in view.subviews { forEachRow(in: child, body) }
    }
}
