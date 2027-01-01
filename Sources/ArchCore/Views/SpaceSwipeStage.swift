// 層を指に合わせて動かし、着地を Core Animation に任せる作りは Zigzag
// (https://github.com/ZigaoWang/zigzag) の `SidebarView.swift` / `Tokens.swift` を参考に移植した。
// Copyright 2026 Zigao Wang. Apache License 2.0（THIRD_PARTY_NOTICES.md）。

import AppKit
import QuartzCore
import SwiftUI

/// スワイプ中だけ表示する、左・中・右のスペースを横に並べた層。
///
/// 触る前から中身を作っておき、指への追従は層を横にずらすだけにする。着地の動きは描画サーバーで
/// 進むので、その間にスペースを切り替えてもメインスレッドの重さで止まらない (#200)。
internal final class SpaceSwipeStageView: NSView {
    private static let settleDuration: TimeInterval = 0.16
    /// macOS が指を離した通知を落とした時に、元の位置へ戻すまでの時間。
    private static let staleAfter: TimeInterval = 3

    private let strip = FlippedView()
    private let clip = CALayer()
    private var pages: [Int: NSHostingView<AnyView>] = [:]
    private var spaces: [Int: Space] = [:]
    private var styleKey = 0
    private var offset: CGFloat = 0
    /// 着地中につかんだ時の、指を置く前のずれ（幅に対する割合）。
    private var pickedUp: CGFloat = 0
    private var finishWork: DispatchWorkItem?
    private var staleWork: DispatchWorkItem?
    private var pendingSwitch: (() -> Void)?
    private var onFinish: (() -> Void)?
    private(set) var isTracking = false
    private(set) var isLanding = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clip.backgroundColor = NSColor.black.cgColor
        layer?.mask = clip
        strip.wantsLayer = true
        addSubview(strip)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // 横だけを切る。縦は隣のスペースの方が長いことがある。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = CGRect(x: 0, y: -5000, width: bounds.width, height: 10000)
        CATransaction.commit()
        placePages()
    }

    private func placePages() {
        let width = bounds.width
        let height = max(bounds.height, 1600)
        strip.frame = NSRect(x: 0, y: 0, width: width, height: height)
        for (side, page) in pages {
            page.frame = NSRect(x: CGFloat(side) * width, y: 0, width: width, height: height)
        }
    }

    /// 中身を用意する。動かしている間は差し替えない。
    func prepare(_ next: [Int: Space], styleKey: Int, page: (Space) -> AnyView) {
        guard !isTracking, !isLanding else { return }
        for side in -1...1 {
            guard let space = next[side] else {
                pages.removeValue(forKey: side)?.removeFromSuperview()
                spaces[side] = nil
                continue
            }
            if spaces[side] == space, self.styleKey == styleKey, pages[side] != nil { continue }
            spaces[side] = space
            let root = AnyView(page(space).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
            if let existing = pages[side] {
                existing.rootView = root
            } else {
                let host = NSHostingView(rootView: root)
                host.sizingOptions = []
                strip.addSubview(host)
                pages[side] = host
            }
        }
        self.styleKey = styleKey
        placePages()
    }

    /// 指の進捗（幅に対する割合）に合わせて層を置き、実際のずれを返す。
    @discardableResult
    func follow(_ progress: CGFloat, onStale: @escaping () -> Void) -> CGFloat {
        if isLanding {
            // 着地の途中でつかんだ。画面に見えている位置から続ける。
            let shown = strip.layer?.presentation()?.transform.m41 ?? offset
            let target = offset
            finish()
            pickedUp = bounds.width > 0 ? (shown - target) / bounds.width : 0
        }
        isTracking = true
        alphaValue = 1
        let total = max(-1, min(1, progress + pickedUp))
        move(to: total * bounds.width)
        staleWork?.cancel()
        let work = DispatchWorkItem(block: onStale)
        staleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.staleAfter, execute: work)
        return total
    }

    /// 層だけを動かす。ビューの frame は変えないので、レイアウトは起きない。
    private func move(to x: CGFloat) {
        guard let layer = strip.layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        offset = (x * scale).rounded() / scale
        let hold = CABasicAnimation(keyPath: "transform.translation.x")
        hold.fromValue = offset
        hold.toValue = offset
        hold.duration = 1e9
        hold.fillMode = .both
        hold.isRemovedOnCompletion = false
        layer.add(hold, forKey: "slide")
    }

    /// 指を離した。先に着地の動きを始め、`switchSpace` はその後に実行する。
    /// - Parameters:
    ///   - direction: 1 は右のスペース、-1 は左、0 は元の位置。
    ///   - velocity: 指の速さ（pt/秒、右向きが正）。
    func land(direction: Int, velocity: CGFloat, switchSpace: (() -> Void)?, completion: @escaping () -> Void) {
        guard isTracking, let layer = strip.layer else {
            switchSpace?()
            completion()
            return
        }
        staleWork?.cancel()
        isTracking = false
        isLanding = true
        pickedUp = 0
        let from = offset
        let target = -CGFloat(direction) * bounds.width
        let distance = from - target

        let spring = CASpringAnimation(perceptualDuration: Self.settleDuration, bounce: 0)
        spring.keyPath = "transform.translation.x"
        if abs(distance) > 0.5 {
            // ばねの初速は「残りの距離を 1 秒に何回」。跳ね返らないよう固有振動数で抑える。
            let natural = sqrt(spring.stiffness / spring.mass)
            spring.initialVelocity = min(-velocity / distance, natural)
        }
        spring.fromValue = from
        spring.toValue = target
        spring.duration = spring.settlingDuration
        spring.fillMode = .both
        spring.isRemovedOnCompletion = false
        layer.add(spring, forKey: "slide")
        offset = target
        CATransaction.flush()

        onFinish = completion
        pendingSwitch = switchSpace
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        finishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration, execute: work)
        DispatchQueue.main.async { [weak self] in self?.runPendingSwitch() }
    }

    private func runPendingSwitch() {
        let work = pendingSwitch
        pendingSwitch = nil
        work?()
    }

    /// 層を片付けて、本物の一覧に戻す。
    func finish() {
        guard isLanding || isTracking else { return }
        runPendingSwitch()
        finishWork?.cancel()
        staleWork?.cancel()
        isLanding = false
        isTracking = false
        alphaValue = 0
        strip.layer?.removeAnimation(forKey: "slide")
        offset = 0
        pickedUp = 0
        let completion = onFinish
        onFinish = nil
        completion?()
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// `SidebarView` のイベント処理と層をつなぐ参照。
@MainActor
internal final class SpaceSwipeStage {
    weak var view: SpaceSwipeStageView?
}

internal struct SpaceSwipeStageRepresentable: NSViewRepresentable {
    let stage: SpaceSwipeStage
    let spaces: [Int: Space]
    /// 中身の見た目を決める値。変わった時は作り直す。
    let styleKey: Int
    let page: (Space) -> AnyView

    func makeNSView(context: Context) -> SpaceSwipeStageView {
        let view = SpaceSwipeStageView(frame: .zero)
        stage.view = view
        view.prepare(spaces, styleKey: styleKey, page: page)
        return view
    }

    func updateNSView(_ nsView: SpaceSwipeStageView, context: Context) {
        stage.view = nsView
        nsView.prepare(spaces, styleKey: styleKey, page: page)
    }
}
