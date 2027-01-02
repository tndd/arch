import AppKit
import SwiftUI

/// サイドバーを開閉する時の動き。
///
/// SwiftUI に動かさせると、毎コマ、ページの幅まで変わって組み直しになる。
/// 幅は一度で変え、ページの面だけを横へ動かして、後ろのサイドバーを見せるか覆う。
@MainActor
internal struct SidebarToggleSlide {
    private static let response: TimeInterval = 0.24

    private let content: NSView
    private let oldFrames: [WindowSlideMark.Part: CGRect]
    private var snapshot: CALayer?

    /// `change` の前後を比べて動かす。動かせない時は `change` だけを行う。
    static func perform(in window: NSWindow?, _ change: () -> Void) {
        guard let content = window?.contentView, content.layer != nil, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return withoutAnimation(change) }
        let slide = SidebarToggleSlide(content: content)
        withoutAnimation(change)
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
        slide.run()
    }

    private init(content: NSView) {
        self.content = content
        let marks = Self.marks(in: content)
        oldFrames = marks.mapValues { $0.convert($0.bounds, to: content) }
        if let frame = oldFrames[.sidebar], let image = content.bitmapImageRepForCachingDisplay(in: frame) {
            // 閉じた後は本物が無いので、ページが覆い終わるまで写しを置く。
            content.cacheDisplay(in: frame, to: image)
            let layer = CALayer()
            layer.contents = image.cgImage
            snapshot = layer
        }
    }

    private func run() {
        guard let root = content.layer else { return }
        let marks = Self.marks(in: content)
        guard let card = marks[.page], let oldCard = oldFrames[.page] else { return }
        let travel = oldCard.minX - card.convert(card.bounds, to: content).minX
        guard abs(travel) > 1 else { return }
        let motion = SidebarSwipeMotion(start: 1, velocity: 0, response: Self.response)

        for layer in Self.layers(from: .page, to: .end, in: content) {
            let animation = motion.animation("position.x", from: travel, to: 0, on: layer)
            animation.isAdditive = true
            animation.isRemovedOnCompletion = true
            layer.add(animation, forKey: "sidebarToggle-\(motion.began)")
        }

        // 目印の面はページのすぐ後ろにあり、SwiftUI の描き直しで中身を外されない。
        guard marks[.sidebar] == nil, let snapshot, let frame = oldFrames[.sidebar], let holder = card.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshot.frame = holder.convert(content.convertToLayer(frame), from: root)
        holder.addSublayer(snapshot)
        CATransaction.setCompletionBlock { snapshot.removeFromSuperlayer() }
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 1
        hold.toValue = 1
        hold.duration = motion.duration
        snapshot.opacity = 0
        snapshot.add(hold, forKey: "hold")
        CATransaction.commit()
    }

    /// 重なりの順に見て、2 つの目印の間にある面。
    fileprivate static func layers(
        from start: WindowSlideMark.Part, to end: WindowSlideMark.Part, in content: NSView
    ) -> [CALayer] {
        let marks = marks(in: content)
        guard let root = content.layer, let first = marks[start]?.layer, let last = marks[end]?.layer else { return [] }
        var containers: Set<ObjectIdentifier> = []
        for mark in [first, last] {
            var parent = mark.superlayer
            while let current = parent { containers.insert(ObjectIdentifier(current)); parent = current.superlayer }
        }
        var found: [CALayer] = []
        var isInside = false
        func visit(_ parent: CALayer) {
            for layer in parent.sublayers ?? [] {
                if layer === first { isInside = true } else if layer === last { isInside = false }
                else if containers.contains(ObjectIdentifier(layer)) { visit(layer) }
                else if isInside { found.append(layer) }
            }
        }
        visit(root)
        return found
    }

    private static func marks(in view: NSView) -> [WindowSlideMark.Part: NSView] {
        if let mark = view as? WindowSlideMarkNSView { return [mark.part: mark] }
        return view.subviews.reduce(into: [:]) { $0.merge(marks(in: $1)) { first, _ in first } }
    }

    fileprivate static func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

/// 畳んでいる間に、画面の端から出すサイドバーの動き。
@MainActor
internal final class SidebarPeekSlide {
    private static let key = "sidebarPeek"
    private static let duration: TimeInterval = 0.18
    private var leaving = 0

    /// 戻す時は、動き終わってから消す。途中でまた出された時は消さない。
    func perform(showing: Bool, width: CGFloat, in window: NSWindow?, _ change: @escaping () -> Void) {
        leaving += 1
        guard let content = window?.contentView, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return SidebarToggleSlide.withoutAnimation(change)
        }
        if showing {
            SidebarToggleSlide.withoutAnimation(change)
            content.needsLayout = true
            content.layoutSubtreeIfNeeded()
            for layer in Self.faces(in: content) { slide(layer, away: width, showing: true) }
            return
        }
        let token = leaving
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard self?.leaving == token else { return }
            SidebarToggleSlide.withoutAnimation(change)
        }
        for layer in Self.faces(in: content) {
            slide(layer, away: width, showing: false)
        }
        CATransaction.commit()
    }

    /// 2 つの目印の間にある面。作ったばかりの面は、描かれるまで層の並びに入らないので、ビューの並びから探す。
    private static func faces(in content: NSView) -> [CALayer] {
        var found: [CALayer] = []
        var isInside = false
        func isMark(_ view: NSView, _ part: WindowSlideMark.Part) -> Bool {
            (view as? WindowSlideMarkNSView)?.part == part || view.subviews.contains { isMark($0, part) }
        }
        for view in content.subviews {
            if isMark(view, .peek) { isInside = true } else if isMark(view, .peekEnd) { isInside = false }
            else if isInside, let layer = view.layer { found.append(layer) }
        }
        return found
    }

    private func slide(_ layer: CALayer, away width: CGFloat, showing: Bool) {
        // 途中で向きが変わった時は、今見えている位置から続ける。
        let isMoving = layer.animation(forKey: Self.key) != nil
        let now = isMoving ? layer.presentation() : nil
        let x = now?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? (showing ? -width : 0)
        let opacity = now?.opacity ?? (showing ? 0 : 1)
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        (move.fromValue, move.toValue) = (x, showing ? 0 : -width)
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue) = (opacity, showing ? 1 : 0)
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = Self.duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if !showing {
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
        }
        layer.add(group, forKey: Self.key)
    }
}

/// 窓の中の、面の始まりと終わりの目印。
internal struct WindowSlideMark: NSViewRepresentable {
    enum Part { case sidebar, page, end, peek, peekEnd }
    let part: Part
    var onWindowChange: ((NSWindow?) -> Void)?

    func makeNSView(context: Context) -> WindowSlideMarkNSView {
        let view = WindowSlideMarkNSView(part: part)
        view.onWindowChange = onWindowChange
        return view
    }

    func updateNSView(_ nsView: WindowSlideMarkNSView, context: Context) {}
}

internal final class WindowSlideMarkNSView: NSView {
    let part: WindowSlideMark.Part
    var onWindowChange: ((NSWindow?) -> Void)?

    init(part: WindowSlideMark.Part) {
        self.part = part
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
