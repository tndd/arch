import AppKit
import SwiftUI

extension SidebarView {
    /// サイドバー下部のスペースインジケーター（非選択ドット＋スライド移動する白い選択ピル）の幾何計算 (#143, #159)。
    public enum SpaceIndicatorLayout {
        public static let dotWidth: CGFloat = 6
        public static let pillWidth: CGFloat = 18
        public static let dotSlotWidth: CGFloat = 14
        public static let pillSlotWidth: CGFloat = 22
        public static let slotSpacing: CGFloat = 6
        public static let barHeight: CGFloat = 22

        public static func totalWidth(count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return pillSlotWidth + CGFloat(count - 1) * (dotSlotWidth + slotSpacing)
        }

        public static func slotWidth(at index: Int, activeIndex: Int) -> CGFloat {
            index == activeIndex ? pillSlotWidth : dotSlotWidth
        }

        public static func slotMinX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            let clampedActive = min(max(0, activeIndex), count - 1)
            let clampedIndex = min(max(0, index), count - 1)
            if clampedIndex <= clampedActive {
                return CGFloat(clampedIndex) * (dotSlotWidth + slotSpacing)
            }
            return pillSlotWidth + CGFloat(clampedIndex - 1) * dotSlotWidth + CGFloat(clampedIndex) * slotSpacing
        }

        public static func slotCenterX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            let clampedActive = min(max(0, activeIndex), max(0, count - 1))
            let clampedIndex = min(max(0, index), max(0, count - 1))
            return slotMinX(at: clampedIndex, activeIndex: clampedActive, count: count)
                + slotWidth(at: clampedIndex, activeIndex: clampedActive) / 2
        }

        public static func pillMinX(activeIndex: Int, count: Int) -> CGFloat {
            let clampedActive = min(max(0, activeIndex), max(0, count - 1))
            return slotCenterX(at: clampedActive, activeIndex: clampedActive, count: count) - pillWidth / 2
        }

        public static func dotMinX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            slotCenterX(at: index, activeIndex: activeIndex, count: count) - dotWidth / 2
        }

        /// スワイプ進捗 (`-1...1`) を加味した連続アクティブインデックス（端では ±0.25 まで弾性許容、#159）。
        public static func continuousActiveIndex(activeIndex: Int, swipeProgress: CGFloat, count: Int) -> CGFloat {
            guard count > 1 else { return 0 }
            let raw = CGFloat(activeIndex) - swipeProgress
            return min(CGFloat(count - 1) + 0.25, max(-0.25, raw))
        }

        /// 連続インデックスに応じた選択ピルの X 座標（隣接スロット間を線形補間＋端ラバーバンド追従、#159）。
        public static func interpolatedPillMinX(continuousActiveIndex: CGFloat, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            if count == 1 { return pillMinX(activeIndex: 0, count: 1) }
            if continuousActiveIndex < 0 {
                return pillMinX(activeIndex: 0, count: count) + continuousActiveIndex * 10
            }
            let maxIdx = CGFloat(count - 1)
            if continuousActiveIndex > maxIdx {
                return pillMinX(activeIndex: count - 1, count: count) + (continuousActiveIndex - maxIdx) * 10
            }
            let lower = Int(floor(continuousActiveIndex))
            let upper = min(count - 1, lower + 1)
            let t = continuousActiveIndex - CGFloat(lower)
            let x0 = pillMinX(activeIndex: lower, count: count)
            let x1 = pillMinX(activeIndex: upper, count: count)
            return x0 + (x1 - x0) * t
        }

        /// 連続インデックスに応じた各非選択ドットの X 座標 (#159)。
        public static func interpolatedDotMinX(at index: Int, continuousActiveIndex: CGFloat, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            let clamped = min(CGFloat(count - 1), max(0, continuousActiveIndex))
            let lower = Int(floor(clamped))
            let upper = min(count - 1, lower + 1)
            let t = clamped - CGFloat(lower)
            let x0 = dotMinX(at: index, activeIndex: lower, count: count)
            let x1 = dotMinX(at: index, activeIndex: upper, count: count)
            return x0 + (x1 - x0) * t
        }

        /// 選択ピルが横切る際の非選択ドットの透明度（0.0〜1.0、#159）。
        public static func interpolatedDotOpacity(at index: Int, continuousActiveIndex: CGFloat) -> Double {
            let dist = abs(CGFloat(index) - continuousActiveIndex)
            return Double(min(1.0, max(0.0, dist)))
        }

        /// 選択ピルが横切る際の非選択ドットのスケール（0.65〜1.0、#159）。
        public static func interpolatedDotScale(at index: Int, continuousActiveIndex: CGFloat) -> CGFloat {
            let dist = min(1.0, abs(CGFloat(index) - continuousActiveIndex))
            return 0.65 + 0.35 * dist
        }
    }
}

/// 下部のスペース表示のうち、指に追従して動く点と選択ピル。
internal struct SidebarSpaceIndicatorMarksView: NSViewRepresentable {
    let swipe: SidebarSwipeState
    let spaceIDs: [UUID]
    let activeID: UUID
    let palette: SidebarThemePalette

    func makeNSView(context: Context) -> SidebarSpaceIndicatorMarksNSView {
        let view = SidebarSpaceIndicatorMarksNSView(activeID: activeID)
        swipe.add(view)
        return view
    }

    func updateNSView(_ nsView: SidebarSpaceIndicatorMarksNSView, context: Context) {
        nsView.update(
            spaceIDs: spaceIDs,
            dot: NSColor(palette.secondaryText.opacity(0.55)),
            pill: NSColor(palette.primaryText.opacity(0.92))
        )
    }
}

internal final class SidebarSpaceIndicatorMarksNSView: NSView, SidebarSwipeFollower {
    private typealias Layout = SidebarView.SpaceIndicatorLayout

    private var spaceIDs: [UUID] = []
    private var activeID: UUID
    private var progress: CGFloat = 0
    private var dots: [CALayer] = []
    private let pill = CALayer()

    init(activeID: UUID) {
        self.activeID = activeID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(pill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        place()
    }

    func update(spaceIDs newIDs: [UUID], dot: NSColor, pill pillColor: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if newIDs != spaceIDs {
            spaceIDs = newIDs
            dots.forEach { $0.removeFromSuperlayer() }
            dots = newIDs.map { _ in CALayer() }
            dots.forEach { layer?.insertSublayer($0, below: pill) }
            place()
        }
        for mark in dots { mark.backgroundColor = dot.cgColor }
        pill.backgroundColor = pillColor.cgColor
    }

    func prepareSwipe(to spaceID: UUID) {}

    func followSwipe(progress newProgress: CGFloat, toward spaceID: UUID?) {
        progress = newProgress
        place()
    }

    func landSwipe(on spaceID: UUID, motion: SidebarSwipeMotion) {
        guard spaceIDs.contains(spaceID) else { return restSwipe(on: spaceID) }
        activeID = spaceID
        progress = 0
        place()
        let (from, to) = (marks(at: motion.start), marks(at: 0))
        for (mark, (start, end)) in zip(dots + [pill], zip(from, to)) {
            mark.add(motion.animation("position.x", from: start.x, to: end.x, on: mark), forKey: "x")
            mark.add(motion.animation("opacity", from: start.opacity, to: end.opacity, on: mark), forKey: "opacity")
            mark.add(motion.animation("transform.scale", from: start.scale, to: end.scale, on: mark), forKey: "scale")
        }
    }

    func restSwipe(on spaceID: UUID) {
        activeID = spaceID
        progress = 0
        place()
    }

    private struct Mark {
        let x: CGFloat
        var opacity: Double = 1
        var scale: CGFloat = 1
    }

    /// 点を左から順に、最後に選択ピルを並べた配置。
    private func marks(at progress: CGFloat) -> [Mark] {
        let count = spaceIDs.count
        let index = Layout.continuousActiveIndex(
            activeIndex: spaceIDs.firstIndex(of: activeID) ?? 0, swipeProgress: progress, count: count
        )
        return spaceIDs.indices.map {
            Mark(
                x: Layout.interpolatedDotMinX(at: $0, continuousActiveIndex: index, count: count) + Layout.dotWidth / 2,
                opacity: Layout.interpolatedDotOpacity(at: $0, continuousActiveIndex: index),
                scale: Layout.interpolatedDotScale(at: $0, continuousActiveIndex: index)
            )
        } + [Mark(x: Layout.interpolatedPillMinX(continuousActiveIndex: index, count: count) + Layout.pillWidth / 2)]
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (mark, state) in zip(dots + [pill], marks(at: progress)) {
            mark.removeAllAnimations()
            let width = mark === pill ? Layout.pillWidth : Layout.dotWidth
            mark.bounds = CGRect(x: 0, y: 0, width: width, height: Layout.dotWidth)
            mark.cornerRadius = Layout.dotWidth / 2
            mark.position = CGPoint(x: state.x, y: bounds.midY)
            mark.opacity = Float(state.opacity)
            mark.transform = CATransform3DMakeScale(state.scale, state.scale, 1)
        }
    }
}

/// ピン留めと Flow の区切り線。Flow にタブがある時は「掃除」ボタンを出す。
internal struct SidebarTodayDividerView: View {
    let store: BrowserStore
    let showsClear: Bool
    let fontSize: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(palette.secondaryText.opacity(0.22))
                .frame(height: 1)

            if showsClear {
                let clearFontSize = max(10, fontSize - 2.5)
                Button {
                    store.clearTodayTabs()
                } label: {
                    HStack(spacing: 4) {
                        BroomIconShape()
                            .fill()
                            .frame(width: clearFontSize, height: clearFontSize)
                            .accessibilityHidden(true)
                        Text(L10n.string("sidebar.clearFlow"))
                    }
                }
                .font(store.appearanceSettings.uiFont(size: clearFontSize, role: .emphasis))
                .foregroundStyle(palette.secondaryText)
                .buttonStyle(.plain)
                .help("\(L10n.string("menu.clearFlowTabs")) (⌘⇧K)")
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 2)
    }
}

/// ライブラリドロワー開閉状態の観測を `SidebarView` 本体から分離するための小サブビュー (#157)。
internal struct SidebarLibraryDrawerButtonView: View {
    let store: BrowserStore
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        Button {
            if store.isHistoryDrawerPresented {
                store.isHistoryDrawerPresented = false
            } else {
                store.toggleHistoryDrawer()
            }
        } label: {
            Image(systemName: "archivebox")
                .font(store.appearanceSettings.uiSymbolFont(size: 12.5 * uiScale, role: .emphasis))
                .foregroundStyle(store.isHistoryDrawerPresented ? palette.primaryText : palette.secondaryText)
                .frame(width: 24, height: 22)
                .background(
                    store.isHistoryDrawerPresented ? palette.activeSurfaceFill : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("sidebar.help.library"))
    }
}
