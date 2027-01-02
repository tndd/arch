import AppKit
import SwiftUI

extension DelightRarity {
    var colors: [CGColor] {
        switch self {
        case .gold:
            return [
                CGColor(srgbRed: 1, green: 0.78, blue: 0.25, alpha: 1),
                CGColor(srgbRed: 1, green: 0.95, blue: 0.68, alpha: 1),
                CGColor(srgbRed: 0.95, green: 0.62, blue: 0.12, alpha: 1)
            ]
        case .rainbow:
            return stride(from: 0.0, to: 1.0, by: 1.0 / 6).map {
                NSColor(hue: $0, saturation: 0.8, brightness: 1, alpha: 1).cgColor
            }
        }
    }
}

/// 演出の動き。始めに一度だけ登録し、あとは描画サーバーに任せる。
///
/// SwiftUI で毎フレーム描き直すと、サイドバー全体の配置までやり直しになり、
/// 配置の途中で更新を求めすぎて AppKit が例外で落ちる。ここでは SwiftUI を更新しない。
@MainActor
internal enum DelightLayers {
    struct Ring {
        var tint: CGColor
        var rarity: DelightRarity?
        var cornerRadius: CGFloat
        var lineWidth: CGFloat
        var spread: CGFloat
        var opacity: Double
        var fill: Double
        var duration: Double
    }

    /// `frame` から外へ広がって消える輪。
    static func addRing(_ ring: Ring, to parent: CALayer, frame: CGRect, begin: CFTimeInterval) {
        let layer = CALayer()
        layer.frame = frame
        layer.cornerRadius = ring.cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = ring.lineWidth
        let color = ring.rarity?.colors.first ?? ring.tint
        layer.borderColor = color
        layer.backgroundColor = color.copy(alpha: color.alpha * ring.fill)
        layer.opacity = 0

        let easeOut = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        var animations: [CAAnimation] = []
        if ring.spread > 0 {
            let end = frame.insetBy(dx: -ring.spread, dy: -ring.spread).size
            animations.append(basic("bounds.size", from: frame.size, to: end, timing: easeOut))
            animations.append(basic(
                "cornerRadius", from: ring.cornerRadius, to: ring.cornerRadius + ring.spread, timing: easeOut
            ))
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, ring.opacity, 0]
        fade.keyTimes = [0, 0.1, 1]
        animations.append(fade)
        if let colors = ring.rarity?.colors {
            let shift = CAKeyframeAnimation(keyPath: "borderColor")
            shift.values = colors
            animations.append(shift)
        }
        parent.addSublayer(layer)
        run(animations, on: layer, begin: begin, duration: ring.duration)
    }

    /// 枠の上下から飛び出す粒。位置は番号から決める。
    static func addParticles(
        count: Int, tint: CGColor, rarity: DelightRarity?, to parent: CALayer,
        frame: CGRect, begin: CFTimeInterval, duration: Double
    ) {
        for index in 0..<count {
            let seed = Double(index)
            let up = index.isMultiple(of: 2)
            let along = (seed * 0.618_034 + (up ? 0.13 : 0.47)).truncatingRemainder(dividingBy: 1)
            let speed = 0.5 + 0.5 * (seed * 0.754_878).truncatingRemainder(dividingBy: 1)
            let radius = 1.2 + speed * 1.3
            let start = CGPoint(x: frame.minX + frame.width * along, y: up ? frame.minY : frame.maxY)
            let drift: CGFloat = (along - 0.5) * 20 * speed
            let fall: CGFloat = (up ? -20.0 : 20.0) * speed + 8
            let end = CGPoint(x: start.x + drift, y: start.y + fall)

            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            dot.cornerRadius = radius
            dot.position = end
            dot.backgroundColor = rarity.map { $0.colors[index % $0.colors.count] } ?? tint
            dot.opacity = 0
            parent.addSublayer(dot)
            run([
                basic("position", from: start, to: end, timing: CAMediaTimingFunction(name: .easeOut)),
                basic("transform.scale", from: 1, to: 0.1),
                basic("opacity", from: 0.9, to: 0)
            ], on: dot, begin: begin, duration: duration)
        }
    }

    static func basic(
        _ keyPath: String, from: Any, to: Any, timing: CAMediaTimingFunction? = nil
    ) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.timingFunction = timing
        return animation
    }

    /// 始まる前と終わった後は、層そのものの値（透明）を見せる。
    static func run(_ animations: [CAAnimation], on layer: CALayer, begin: CFTimeInterval, duration: Double) {
        let group = CAAnimationGroup()
        group.animations = animations
        for animation in animations { animation.duration = duration }
        group.duration = duration
        group.beginTime = layer.convertTime(begin, from: nil)
        layer.add(group, forKey: "delight")
    }

    /// 暗黙の動きを付けずに層を組み立てる。
    static func build(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

/// 閉じた行の跡に重ねる演出。一覧の SwiftUI には触れず、操作も受け取らない。
@MainActor
internal final class DelightStageView: NSView, DelightStage {
    /// 一度に出す粒の上限。
    private static let maxParticles = 60

    private let store: BrowserStore
    /// 今見えている一覧。
    weak var page: NSView?

    init(store: BrowserStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        store.delight.addStage(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func clear() {
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    func show(_ bursts: [DelightBurst]) {
        guard let root = layer, window != nil, !isHiddenOrHasHiddenAncestor, let page else { return }
        // 画面の外の行には層を作らない。
        let visible = visibleRect.insetBy(dx: 0, dy: -20)
        var rows: [UUID: NSView] = [:]
        Self.collectRows(in: page, into: &rows)
        let shown = bursts.compactMap { burst -> (burst: DelightBurst, rect: CGRect)? in
            guard let row = rows[burst.tabID] else { return nil }
            let rect = convert(row.bounds, from: row)
            return visible.intersects(rect) ? (burst, rect) : nil
        }
        guard !shown.isEmpty else { return }

        let isFull = store.delight.level == .full
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let isDark = store.activeSpace.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        let text = isDark ? CGColor(gray: 1, alpha: 0.92) : CGColor(gray: 0, alpha: 0.88)
        let scale = window?.backingScaleFactor ?? 2
        let now = CACurrentMediaTime()
        let container = CALayer()
        var end = 0.0

        DelightLayers.build {
            for (burst, rect) in shown {
                let begin = now + burst.delay
                end = max(end, burst.delay + burst.duration)
                if let tab = burst.ghost {
                    addGhost(of: tab, to: container, frame: rect, begin: begin, isDark: isDark, text: text, scale: scale)
                }
                let strength = Double(burst.step) / Double(DelightCombo.maxStep)
                DelightLayers.addRing(DelightLayers.Ring(
                    tint: NSColor.controlAccentColor.cgColor, rarity: burst.rarity, cornerRadius: 8,
                    lineWidth: isFull ? 1 + 1.5 * strength : 1,
                    spread: reduceMotion ? 0 : (isFull ? 4 + 3 * strength : 4),
                    opacity: isFull ? 0.65 + 0.35 * strength : 0.45,
                    fill: isFull ? 0.10 + 0.22 * strength : 0.06,
                    duration: burst.duration
                ), to: container, frame: rect, begin: begin)
                if isFull, !reduceMotion {
                    let wanted = burst.rarity == nil ? 3 + burst.step * 2 : 24
                    DelightLayers.addParticles(
                        count: min(wanted, max(2, Self.maxParticles / shown.count)), tint: text, rarity: burst.rarity,
                        to: container, frame: rect, begin: begin, duration: burst.duration
                    )
                }
            }
            root.addSublayer(container)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + end + 0.05) { container.removeFromSuperlayer() }
    }

    private static func collectRows(in view: NSView, into rows: inout [UUID: NSView]) {
        if let row = view as? SidebarItemInteractionNSView {
            if let id = row.tabID { rows[id] = row }
            return
        }
        for child in view.subviews { collectRows(in: child, into: &rows) }
    }

    /// 弾けるまでの間、元の行の代わりに見せる絵。
    private func addGhost(
        of tab: BrowserTab, to parent: CALayer, frame: CGRect, begin: CFTimeInterval,
        isDark: Bool, text: CGColor, scale: CGFloat
    ) {
        let appearance = store.appearanceSettings
        let iconSize = appearance.sidebarRowIconSize
        let row = CALayer()
        row.frame = frame
        row.cornerRadius = 8
        row.cornerCurve = .continuous
        row.backgroundColor = CGColor(gray: isDark ? 1 : 0, alpha: 0.055)

        if let host = URLResolver.host(for: tab.url),
           let image = FaviconCache.shared.memoryCachedImage(
               forHost: host, iconURL: tab.faviconURL, isDarkBackground: isDark
           ) {
            let icon = CALayer()
            icon.frame = CGRect(x: 8, y: (frame.height - iconSize) / 2, width: iconSize, height: iconSize)
            icon.contents = image.layerContents(forContentsScale: scale)
            icon.contentsGravity = .resizeAspect
            row.addSublayer(icon)
        }
        let font = appearance.uiNSFont(size: appearance.sidebarRowFontSize)
        let title = CATextLayer()
        title.string = tab.displayTitle
        title.font = font
        title.fontSize = font.pointSize
        title.foregroundColor = text
        title.truncationMode = .end
        title.contentsScale = scale
        let height = ceil(font.ascender - font.descender + font.leading)
        let x = 16 + iconSize
        title.frame = CGRect(x: x, y: (frame.height - height) / 2, width: max(0, frame.width - x - 8), height: height)
        row.addSublayer(title)

        row.opacity = 0
        parent.addSublayer(row)
        let pop = 0.12
        let now = CACurrentMediaTime()
        let total = max(0, begin - now) + pop
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: (total - pop) / total), 1]
        DelightLayers.run([fade], on: row, begin: now, duration: total)
    }
}

/// 押した時や変化があった時に、行やタイルから広がる波紋。現れた時に一度だけ動く。
internal struct DelightRippleView: NSViewRepresentable {
    let tint: Color
    let rarity: DelightRarity?
    let cornerRadius: CGFloat
    let duration: Double
    let reduceMotion: Bool

    func makeNSView(context: Context) -> RippleNSView {
        let view = RippleNSView()
        view.configuration = self
        return view
    }

    func updateNSView(_ nsView: RippleNSView, context: Context) {}

    final class RippleNSView: NSView {
        var configuration: DelightRippleView?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            // 大きさが決まった最初の 1 回だけ登録する。
            guard let root = layer, window != nil, !bounds.isEmpty, let ripple = configuration else { return }
            configuration = nil
            let begin = CACurrentMediaTime()
            let tint = NSColor(ripple.tint).cgColor
            DelightLayers.build {
                var ring = DelightLayers.Ring(
                    tint: tint, rarity: ripple.rarity, cornerRadius: ripple.cornerRadius,
                    lineWidth: ripple.rarity == nil ? 1 : 2, spread: ripple.reduceMotion ? 0 : 7,
                    opacity: ripple.rarity == nil ? 0.73 : 1, fill: 0, duration: ripple.duration
                )
                DelightLayers.addRing(ring, to: root, frame: bounds, begin: begin)
                // 外側のにじみ。
                ring.lineWidth = 3
                ring.opacity *= 0.25
                DelightLayers.addRing(ring, to: root, frame: bounds.insetBy(dx: -1, dy: -1), begin: begin)
                if !ripple.reduceMotion { addShine(to: root, begin: begin) }
            }
        }

        private func addShine(to root: CALayer, begin: CFTimeInterval) {
            let clip = CALayer()
            clip.frame = bounds
            clip.cornerRadius = 8
            clip.masksToBounds = true
            let shine = CAGradientLayer()
            shine.frame = bounds
            shine.colors = [0, 0.42, 0].map { CGColor(gray: 1, alpha: $0) }
            shine.startPoint = CGPoint(x: 0.26, y: 0)
            shine.endPoint = CGPoint(x: 0.74, y: 1)
            shine.opacity = 0
            clip.addSublayer(shine)
            root.addSublayer(clip)
            let travel = bounds.width * 0.85
            DelightLayers.run([
                DelightLayers.basic("position.x", from: bounds.midX - travel, to: bounds.midX + travel),
                DelightLayers.basic("opacity", from: 1, to: 0)
            ], on: shine, begin: begin, duration: 0.21)
        }
    }
}
