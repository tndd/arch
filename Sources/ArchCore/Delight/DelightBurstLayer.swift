import SwiftUI

extension DelightRarity? {
    /// 波紋の色。通常は元の色のまま。
    func ringStyle(_ tint: Color) -> AnyShapeStyle {
        switch self {
        case nil: AnyShapeStyle(tint)
        case .gold: AnyShapeStyle(LinearGradient(
            colors: Self.goldColors, startPoint: .topLeading, endPoint: .bottomTrailing
        ))
        case .rainbow: AnyShapeStyle(AngularGradient(colors: Self.rainbowColors, center: .center))
        }
    }

    func particleColor(_ index: Int, tint: Color) -> Color {
        switch self {
        case nil: tint
        case .gold: Self.goldColors[index % Self.goldColors.count]
        case .rainbow: Self.rainbowColors[index % Self.rainbowColors.count]
        }
    }

    private static var goldColors: [Color] {
        [Color(red: 1, green: 0.78, blue: 0.25), Color(red: 1, green: 0.95, blue: 0.68), Color(red: 0.95, green: 0.62, blue: 0.12)]
    }

    private static var rainbowColors: [Color] {
        [.red, .orange, .yellow, .green, .cyan, .purple, .red]
    }
}

/// 閉じた行の跡に演出を重ねる。一覧の行とは別に描き直し、操作も受け取らない。
internal struct DelightBurstLayer: View {
    let store: BrowserStore
    let spaceID: UUID
    let palette: SidebarThemePalette

    var body: some View {
        let bursts = store.delight.bursts.filter { $0.spaceID == spaceID }
        // 行が減って一覧が縮んでも、終わるまで切れないように高さを残す。
        Color.clear
            .frame(width: 1, height: bursts.map(\.rect.maxY).max() ?? 0)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(bursts) { burst in
                        DelightBurstView(
                            burst: burst, isFull: store.delight.level == .full,
                            appearance: store.appearanceSettings, palette: palette
                        )
                        .frame(width: burst.rect.width, height: burst.rect.height)
                        .offset(x: burst.rect.minX, y: burst.rect.minY)
                    }
                }
                .fixedSize()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DelightBurstView: View {
    let burst: DelightBurst
    let isFull: Bool
    let appearance: AppearanceSettings
    let palette: SidebarThemePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 粒が行の外へ飛び出す分。
    private static let margin: CGFloat = 36
    private static let popDuration = 0.12

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(burst.start)
            let t = min(1, max(0, elapsed / burst.duration))
            ZStack {
                if let tab = burst.ghost, elapsed < Self.popDuration {
                    let pop = max(0, elapsed / Self.popDuration)
                    ghost(tab)
                        .scaleEffect(reduceMotion ? 1 : 1 + 0.05 * pop)
                        .opacity(1 - pop)
                }
                if elapsed >= 0, t < 1 {
                    ring(t)
                    if isFull, !reduceMotion {
                        particles(t).padding(-Self.margin)
                    }
                }
            }
        }
    }

    private func ghost(_ tab: BrowserTab) -> some View {
        let fontSize = appearance.sidebarRowFontSize
        let iconSize = appearance.sidebarRowIconSize
        return HStack(spacing: 8) {
            FaviconView(
                host: URLResolver.host(for: tab.url), iconURL: tab.faviconURL, fallbackText: tab.displayTitle,
                size: iconSize, isDarkBackground: palette.isDarkTheme
            )
            Text(tab.displayTitle)
                .font(appearance.uiFont(size: fontSize, role: .body))
                .foregroundStyle(palette.primaryText.opacity(0.86))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.surfaceFill.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func ring(_ t: Double) -> some View {
        let strength = Double(burst.step) / Double(DelightCombo.maxStep)
        let spread = reduceMotion ? 0 : (1 - pow(1 - t, 3)) * (isFull ? 5 + 6 * strength : 4)
        let fade = min(t / 0.08, (1 - t) / 0.92) * (isFull ? 0.65 + 0.35 * strength : 0.45)
        let style = burst.rarity.ringStyle(.accentColor)
        let shape = RoundedRectangle(cornerRadius: 8 + spread * 0.5, style: .continuous)
        return shape
            .fill(style)
            .opacity((1 - t) * (isFull ? 0.10 + 0.22 * strength : 0.06))
            .overlay(shape.strokeBorder(style, lineWidth: isFull ? 1 + 1.5 * strength : 1))
            .padding(-spread)
            .opacity(fade)
    }

    /// 段が上がるほど増える粒。位置は番号から決め、描くたびに揺れないようにする。
    private func particles(_ t: Double) -> some View {
        let count = burst.rarity == nil ? 3 + burst.step * 2 : 24
        let size = burst.rect.size
        return Canvas { context, _ in
            let out = 1 - pow(1 - t, 3)
            for index in 0..<count {
                let seed = Double(index)
                let along = (seed * 0.618_034 + 0.13).truncatingRemainder(dividingBy: 1)
                let speed = 0.5 + 0.5 * (seed * 0.754_878).truncatingRemainder(dividingBy: 1)
                let up = index.isMultiple(of: 2)
                let travel = out * speed * 26
                let x = Self.margin + size.width * along + (along - 0.5) * travel
                let y = Self.margin + size.height / 2 + (up ? -1 : 1) * travel + 14 * t * t
                let radius = (1 - t) * (1.2 + speed * 1.3)
                context.opacity = (1 - t) * 0.9
                context.fill(
                    Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                    with: .color(burst.rarity.particleColor(index, tint: .accentColor))
                )
            }
        }
    }
}
