import AppKit
import SwiftUI

/// スペースのテーマ色。スワイプと着地の進み具合に合わせて、隣のスペースの色と混ぜる (#200)。
internal struct SpaceThemeGradientView: View {
    let store: BrowserStore
    var opacity: (Space) -> Double = { _ in 1 }
    @Environment(SidebarSwipeState.self) private var swipe: SidebarSwipeState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = store.isSystemDarkMode
        SpaceThemeGradientLayer(
            activeID: store.activeSpaceID,
            themes: Dictionary(store.spaceOutlines.map { space in
                (space.id, SpaceThemeStops(
                    primary: space.effectivePrimaryColor(isSystemDarkMode: isDark),
                    secondary: space.effectiveSecondaryColor(isSystemDarkMode: isDark),
                    opacity: opacity(space)
                ))
            }, uniquingKeysWith: { first, _ in first }),
            swipe: swipe,
            reduceMotion: reduceMotion
        )
    }
}

internal struct SpaceThemeStops: Equatable {
    var primary: RGBAColor
    var secondary: RGBAColor
    var opacity: Double

    func mixed(with other: SpaceThemeStops, weight: Double) -> SpaceThemeStops {
        SpaceThemeStops(
            primary: primary.mixed(with: other.primary, weight: weight),
            secondary: secondary.mixed(with: other.secondary, weight: weight),
            opacity: opacity + (other.opacity - opacity) * weight
        )
    }

    var colors: [CGColor] {
        [primary, secondary].map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) }
    }
}

private struct SpaceThemeGradientLayer: NSViewRepresentable {
    let activeID: UUID
    let themes: [UUID: SpaceThemeStops]
    let swipe: SidebarSwipeState?
    let reduceMotion: Bool

    func makeNSView(context: Context) -> SpaceThemeGradientNSView {
        let view = SpaceThemeGradientNSView(activeID: activeID, themes: themes)
        swipe?.add(view)
        return view
    }

    func updateNSView(_ nsView: SpaceThemeGradientNSView, context: Context) {
        nsView.update(activeID: activeID, themes: themes, animated: !reduceMotion)
    }
}

internal final class SpaceThemeGradientNSView: NSView, SidebarSwipeFollower {
    private let gradient = CAGradientLayer()
    private var themes: [UUID: SpaceThemeStops]
    private var activeID: UUID
    /// 今見せている色。動きの途中では、向かっている先の色。
    private(set) var shown: SpaceThemeStops
    private var isFollowing = false

    init(activeID: UUID, themes: [UUID: SpaceThemeStops]) {
        self.activeID = activeID
        self.themes = themes
        shown = themes[activeID] ?? SpaceThemeStops(
            primary: .lightModeNeutralPrimary, secondary: .lightModeNeutralSecondary, opacity: 1
        )
        super.init(frame: .zero)
        layer = gradient
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        apply(shown)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(activeID newID: UUID, themes newThemes: [UUID: SpaceThemeStops], animated: Bool) {
        themes = newThemes
        // スワイプの着地は、選択が変わる前にこの色へ向かい始めている。
        activeID = newID
        guard !isFollowing, let next = newThemes[newID], next != shown else { return }
        fade(to: next, animated: animated)
    }

    func prepareSwipe(to spaceID: UUID) {}

    func followSwipe(progress: CGFloat, toward spaceID: UUID?) {
        guard let active = themes[activeID] else { return }
        isFollowing = true
        let weight = Double(min(1, abs(progress)))
        apply(spaceID.flatMap { themes[$0] }.map { active.mixed(with: $0, weight: weight) } ?? active)
    }

    func landSwipe(on spaceID: UUID, motion: SidebarSwipeMotion) {
        guard let next = themes[spaceID] else { return }
        isFollowing = false
        activeID = spaceID
        // クリックでの切り替えでは、選択の変化に合わせて先に変わり始めている。
        guard next != shown else { return }
        let (from, fromOpacity) = current
        apply(next)
        gradient.add(motion.animation("colors", from: from, to: next.colors, on: gradient), forKey: "colors")
        gradient.add(motion.animation("opacity", from: fromOpacity, to: next.opacity, on: gradient), forKey: "opacity")
    }

    func restSwipe(on spaceID: UUID) {
        isFollowing = false
        activeID = spaceID
        if let next = themes[spaceID], next != shown { apply(next) }
    }

    /// 動きの途中なら、今画面に出ている色。
    private var current: ([CGColor], Double) {
        guard gradient.animation(forKey: "colors") != nil, let visible = gradient.presentation() else {
            return (shown.colors, shown.opacity)
        }
        return (visible.colors as? [CGColor] ?? shown.colors, Double(visible.opacity))
    }

    private func fade(to next: SpaceThemeStops, animated: Bool) {
        let (from, fromOpacity) = current
        apply(next)
        guard animated, window != nil else { return }
        for (key, start, end) in [("colors", from as Any, next.colors as Any), ("opacity", fromOpacity, next.opacity)] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = 0.24
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            gradient.add(animation, forKey: key)
        }
    }

    private func apply(_ stops: SpaceThemeStops) {
        shown = stops
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.removeAllAnimations()
        gradient.colors = stops.colors
        gradient.opacity = Float(stops.opacity)
        CATransaction.commit()
    }
}

internal struct SpaceThemeBackdropView: View {
    let store: BrowserStore

    var body: some View {
        let activeSpace = store.activeSpaceOutline
        let isFullScreen = store.isFullScreen
        let isBlurActive = !isFullScreen && activeSpace.isSidebarBlurEnabled

        ZStack {
            // Keep NSVisualEffectView permanently mounted and toggle its active/hidden state
            // rather than destroying/recreating it across fullscreen transitions (#97).
            SidebarVibrancyBackdropView(
                material: activeSpace.sidebarBlurMaterial,
                isActive: isBlurActive
            )
            SpaceThemeGradientView(store: store) { space in
                !isFullScreen && space.isSidebarBlurEnabled ? max(0.0, min(1.0, space.sidebarThemeOpacity)) : 1.0
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            WindowDragRegionView()
                .frame(height: max(10, CGFloat(store.appearanceSettings.bezelThickness)))
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}

internal struct SidebarVibrancyBackdropView: NSViewRepresentable {
    let material: SidebarBlurMaterial
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var isActive: Bool = true

    private var appKitMaterial: NSVisualEffectView.Material {
        switch material {
        case .hudWindow: return .hudWindow
        case .popover: return .popover
        case .menu: return .menu
        case .underWindowBackground: return .underWindowBackground
        case .sidebar: return .sidebar
        case .headerView: return .headerView
        case .fullScreenUI: return .fullScreenUI
        }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = blendingMode
        view.state = isActive ? .followsWindowActiveState : .inactive
        view.material = appKitMaterial
        view.isEmphasized = false
        view.isHidden = !isActive
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != appKitMaterial {
            nsView.material = appKitMaterial
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
        let targetState: NSVisualEffectView.State = isActive ? .followsWindowActiveState : .inactive
        if nsView.state != targetState {
            nsView.state = targetState
        }
        if nsView.isHidden != !isActive {
            nsView.isHidden = !isActive
        }
        if nsView.isEmphasized {
            nsView.isEmphasized = false
        }
    }
}

internal struct FloatingSidebarOverlayView: View {
    let store: BrowserStore

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpaceOutline
        let isDark = activeSpace.effectiveIsDark(isSystemDarkMode: isSystemDark)

        HStack(spacing: 0) {
            SidebarView(store: store, isFloatingOverlay: true)
                .background(
                    ZStack {
                        if activeSpace.isSidebarBlurEnabled {
                            SidebarVibrancyBackdropView(
                                material: activeSpace.sidebarBlurMaterial,
                                blendingMode: .withinWindow
                            )
                        }
                        SpaceThemeGradientView(store: store) { space in
                            space.isSidebarBlurEnabled ? max(0.76, min(1.0, space.sidebarThemeOpacity)) : 1.0
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 18, x: 4, y: 6)
                .padding(.leading, 4)
                .padding(.vertical, 4)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
