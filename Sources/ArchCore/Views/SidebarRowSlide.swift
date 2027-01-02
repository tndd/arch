import AppKit
import SwiftUI

/// 一覧の中の、行の位置と大きさを決めるもの。変わったら `SidebarRowSlide` が動きを付ける。
internal struct SidebarRowState: Equatable {
    struct Row: Equatable {
        let id: UUID
        let isPinned: Bool
        let folderID: UUID?
    }

    struct Folder: Equatable {
        let id: UUID
        let parentID: UUID?
        let isExpanded: Bool
    }

    var rows: [Row]
    var folders: [Folder]
    var isCollapsed: Bool
    var renamingFolderID: UUID?
    var selectedID: UUID?
    /// ドラッグ中に空けている場所。
    var dropTarget: BrowserStore.SidebarTabDropTarget?

    func hasSameLayout(as other: Self) -> Bool {
        var other = other
        other.selectedID = selectedID
        return self == other
    }
}

/// サイドバーの並びが変わった時の動き。
///
/// SwiftUI に動かさせると、終わるまで毎コマ、サイドバー全体の配置がやり直しになる。
/// 配置は一度で済ませ、元の位置からのずれだけを描画サーバーに戻させる。
@MainActor
internal struct SidebarRowSlide {
    private static let response: TimeInterval = 0.27
    private static let selectionResponse: TimeInterval = 0.2
    private static let insertedOffset = CGPoint(x: 0, y: -10)

    private struct Move {
        let rect: CGRect
        let offset: CGPoint
        let fades: Bool
        var isPager = false
    }

    private static let pagerID = AnyHashable("pager")

    private let root: NSView
    private let scope: Scope
    private let oldItems: [AnyHashable: CGRect]

    enum Scope {
        /// 1 スペース分の一覧の中。
        case page
        /// 一覧の外。グリッドのタイルと、一覧そのもの。
        case grid
    }

    init(_ scope: Scope, in root: NSView) {
        self.root = root
        self.scope = scope
        oldItems = Self.items(scope, in: root)
    }

    /// 配置が済んだ後に呼ぶ。
    func run() {
        let moves = Self.items(scope, in: root).compactMap { id, new -> Move? in
            guard let old = oldItems[id] else { return Move(rect: new, offset: Self.insertedOffset, fades: true) }
            let offset = CGPoint(x: old.minX - new.minX, y: old.minY - new.minY)
            // 名前の変更で開いたフォルダのように、同じ物の大きさが変わった時は中身をなじませる。
            let resized = scope == .page && abs(old.height - new.height) > 1
            guard resized || abs(offset.x) > 0.5 || abs(offset.y) > 0.5 else { return nil }
            return Move(rect: new, offset: offset, fades: resized, isPager: id == Self.pagerID)
        }
        guard let first = moves.first, let layer = root.layer else { return }
        let area = moves.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        slide(sublayersOf: layer, area: area, moves: moves, motion: Self.motion(Self.response))
    }

    /// 選択の面だけを、前の行から動かす。選択の面は、行と同じ大きさの層。
    func runSelection(from oldID: UUID?, to newID: UUID?) {
        guard let layer = root.layer, let from = oldID.flatMap({ oldItems[$0] }),
              let to = newID.flatMap({ Self.items(scope, in: root)[$0] }) else { return }
        let motion = Self.motion(Self.selectionResponse)
        func visit(_ parent: CALayer) {
            for layer in parent.sublayers ?? [] where !layer.isHidden {
                let frame = frame(of: layer)
                guard frame.isEmpty || frame.intersects(to) else { continue }
                if abs(frame.midY - to.midY) < 1, abs(frame.height - to.height) < 1, abs(frame.width - to.width) < 1 {
                    move(layer, in: parent, by: CGPoint(x: 0, y: from.midY - to.midY), motion: motion)
                } else {
                    visit(layer)
                }
            }
        }
        visit(layer)
    }

    private static func motion(_ response: TimeInterval) -> SidebarSwipeMotion {
        SidebarSwipeMotion(start: 1, velocity: 0, response: response)
    }

    private func frame(of layer: CALayer) -> CGRect {
        root.convertFromLayer(layer.convert(layer.bounds, to: root.layer))
    }

    /// 続けて動かした時は、前の動きに足し合わせる。
    private func move(_ layer: CALayer, in parent: CALayer, by offset: CGPoint, motion: SidebarSwipeMotion) {
        let origin = parent.convert(root.convertToLayer(CGPoint.zero), from: root.layer)
        let moved = parent.convert(root.convertToLayer(offset), from: root.layer)
        for (key, value) in [("position.x", moved.x - origin.x), ("position.y", moved.y - origin.y)] where value != 0 {
            let animation = motion.animation(key, from: value, to: 0, on: layer)
            animation.isAdditive = true
            animation.isRemovedOnCompletion = true
            layer.add(animation, forKey: "rowSlide-\(key)-\(motion.began)")
        }
    }

    private func slide(sublayersOf parent: CALayer, area: CGRect, moves: [Move], motion: SidebarSwipeMotion) {
        for layer in parent.sublayers ?? [] where !layer.isHidden && !(layer.delegate is SidebarDragCardNSView) {
            let frame = frame(of: layer)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let isPager = layer.delegate is SidebarSpacePagerNSView
            guard !frame.isEmpty || isPager, let move = moves.first(where: {
                $0.isPager == isPager && (isPager || $0.rect.contains(center)
                    && frame.height <= $0.rect.height + 24 && frame.width <= $0.rect.width + 24)
            }) else {
                if !isPager, frame.isEmpty || frame.intersects(area) {
                    slide(sublayersOf: layer, area: area, moves: moves, motion: motion)
                }
                continue
            }
            self.move(layer, in: parent, by: move.offset, motion: motion)
            if move.fades {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.duration = 0.18
                layer.add(fade, forKey: "rowFade")
            }
        }
    }

    private static func items(_ scope: Scope, in root: NSView) -> [AnyHashable: CGRect] {
        var result: [AnyHashable: CGRect] = [:]
        func visit(_ view: NSView) {
            let id: AnyHashable? = switch view {
            case let row as SidebarItemInteractionNSView: row.tabID
            case is SidebarSpacePagerNSView: pagerID
            case is SidebarSlideMarkNSView: AnyHashable(ObjectIdentifier(view))
            default: nil
            }
            guard let id else { return view.subviews.forEach(visit) }
            result[id] = view.convert(view.bounds, to: root)
        }
        visit(root)
        return result
    }
}

/// タブではない行（フォルダ、区切り、「新規タブ」）の位置の目印。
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
