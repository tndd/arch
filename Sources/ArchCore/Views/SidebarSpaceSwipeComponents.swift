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

/// 指に追従するスワイプと着地の状態。進捗は毎コマ変わるので、読むビューを横移動と色の混ぜ込みに絞る (#200)。
///
/// 位置は常に「動き出した時のスペース」を原点に測る。確定時に進捗を付け替えて 0 へ戻す方式だと、
/// 付け替えと着地が 1 回の描画にまとめられ、見えていた一覧が別の位置から滑り直す。
@Observable
@MainActor
internal final class SidebarSwipeState {
    /// 原点からの移動量（`-1...1`、負＝次のスペースへ）。静止中は `0`。
    private(set) var progress: CGFloat = 0
    /// 選択中スペースのページ位置。着地中だけ `±1`、それ以外は `0`。
    private(set) var activeSide: CGFloat = 0
    /// 選択中と並べて見せるスペース。指の追従中は移動先、着地中は移動元。
    private(set) var previewID: UUID?
    private(set) var isMoving = false
    /// サイドバーが表示し終えたスペース。切り替え直後に背景だけ先に変わるのを防ぐ。サイドバーがない間は `nil`。
    private(set) var settledID: UUID?
    @ObservationIgnored private var owner: UUID?
    /// 直近の移動に使う動き。指に追従している間は `nil`。
    @ObservationIgnored private(set) var animation: Animation?
    @ObservationIgnored private var generation = 0

    /// `previewID` を置くページ位置。
    var previewSide: CGFloat {
        if activeSide != 0 { return 0 }
        return progress > 0 || (progress == 0 && lastDirection > 0) ? -1 : 1
    }
    @ObservationIgnored private var lastDirection: CGFloat = 0

    /// 背景色に `previewID` 側の色を混ぜる割合（`0...1`）。
    var previewWeight: Double {
        let moved = Double(min(1, abs(progress)))
        return activeSide == 0 ? moved : 1 - moved
    }

    func attach(_ newOwner: UUID, showing spaceID: UUID) {
        owner = newOwner
        if settledID != spaceID { settledID = spaceID }
    }

    /// 固定表示と浮いた表示が入れ替わる時、後から現れた側の状態は消さない。
    func detach(_ oldOwner: UUID) {
        guard owner == oldOwner else { return }
        owner = nil
        settledID = nil
        reset()
    }

    func follow(progress newProgress: CGFloat, previewID newPreviewID: UUID?) {
        generation += 1
        animation = nil
        if newProgress != 0 { lastDirection = newProgress }
        if activeSide != 0 { activeSide = 0 }
        if previewID != newPreviewID { previewID = newPreviewID }
        if !isMoving { isMoving = true }
        progress = newProgress
    }

    /// 選択が `sourceID` から隣へ移った後、今見えている位置から着地させる。
    func land(offset: Int, from sourceID: UUID, animation: Animation) {
        activeSide = offset > 0 ? 1 : -1
        previewID = sourceID
        isMoving = true
        run(animation, to: -activeSide)
    }

    func cancel(animation: Animation?) {
        guard let animation, isMoving else { return reset() }
        run(animation, to: activeSide == 0 ? 0 : -activeSide)
    }

    func reset() {
        generation += 1
        animation = nil
        if progress != 0 { progress = 0 }
        if activeSide != 0 { activeSide = 0 }
        if previewID != nil { previewID = nil }
        if isMoving { isMoving = false }
    }

    private func run(_ animation: Animation, to target: CGFloat) {
        generation += 1
        let current = generation
        // ページの入れ替えと同時に進捗を動かすと、追加した列に着地の動きが届かず居残る。入れ替えを先に反映させる。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current else { return }
            self.animation = animation
            // 時間を決め打ちすると、切り替えの描画が重い時に動きの途中で打ち切られる。
            withAnimation(animation, completionCriteria: .removed) {
                self.progress = target
            } completion: { [weak self] in
                guard let self, self.generation == current else { return }
                self.reset()
            }
        }
    }
}

internal struct SidebarSwipeOffset: ViewModifier {
    let swipe: SidebarSwipeState
    let isPreview: Bool
    let pageWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(SidebarPageOffset(
                progress: swipe.progress,
                side: isPreview ? swipe.previewSide : swipe.activeSide,
                pageWidth: pageWidth
            ))
            .animation(swipe.animation, value: swipe.progress)
    }
}

/// 進捗だけを補間し、ページ位置は即座に切り替える。
private struct SidebarPageOffset: ViewModifier, Animatable {
    var progress: CGFloat
    let side: CGFloat
    let pageWidth: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(x: (side + progress) * pageWidth)
    }
}

/// 下部のスペース表示のうち、指に追従して動く点と選択ピル。
internal struct SidebarSpaceIndicatorMarksView: View {
    let swipe: SidebarSwipeState
    let spaceIDs: [UUID]
    let activeIndex: Int
    let palette: SidebarThemePalette

    private typealias Layout = SidebarView.SpaceIndicatorLayout

    var body: some View {
        let count = spaceIDs.count
        let continuousIdx = Layout.continuousActiveIndex(
            activeIndex: activeIndex,
            swipeProgress: swipe.progress + swipe.activeSide,
            count: count
        )

        ZStack(alignment: .leading) {
            // 非選択ドット（スペース色は反映せず白系モノトーンで統一、スワイプ進捗に連動遷移）
            ForEach(Array(spaceIDs.enumerated()), id: \.element) { index, _ in
                Circle()
                    .fill(palette.secondaryText.opacity(0.55))
                    .frame(width: Layout.dotWidth, height: Layout.dotWidth)
                    .opacity(Layout.interpolatedDotOpacity(at: index, continuousActiveIndex: continuousIdx))
                    .scaleEffect(Layout.interpolatedDotScale(at: index, continuousActiveIndex: continuousIdx))
                    .offset(x: Layout.interpolatedDotMinX(at: index, continuousActiveIndex: continuousIdx, count: count))
                    .allowsHitTesting(false)
            }

            // スワイプ・切替にリアルタイム連動して左右へ滑らかにスライドする常駐の白い選択ピル (#143, #159)
            Capsule()
                .fill(palette.primaryText.opacity(0.92))
                .frame(width: Layout.pillWidth, height: Layout.dotWidth)
                .offset(x: Layout.interpolatedPillMinX(continuousActiveIndex: continuousIdx, count: count))
                .allowsHitTesting(false)
        }
        .animation(swipe.animation, value: swipe.progress)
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

/// スワイプ・スライド遷移中に隣接／退場スペースを軽量プレビュー描画するビュー (#159)。
internal struct SidebarSpacePreviewColumnView: View {
    let store: BrowserStore
    let space: Space
    let fontSize: CGFloat
    let rowIconSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SidebarSpaceHeaderRowView(
                store: store,
                spaceOverride: space,
                fontSize: fontSize,
                uiScale: uiScale,
                palette: palette
            )

            if !space.isPinnedSectionCollapsed {
                let topPinned = space.topLevelPinnedTabs
                let rootFolders = space.childFolders(of: nil)
                if !topPinned.isEmpty || !rootFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        // 本物と同じく、タブがなくても入れ物を置いて余白を揃える。
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(topPinned) { tab in
                                previewTabRow(tab: tab)
                            }
                        }
                        ForEach(rootFolders) { folder in
                            previewFolderTree(folder: folder)
                        }
                    }
                }
            }

            SidebarTodayDividerView(
                store: store,
                showsClear: !space.todayTabs.isEmpty,
                fontSize: fontSize,
                palette: palette
            )

            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(store.appearanceSettings.uiSymbolFont(size: max(11, fontSize * 0.85), role: .label))
                    .frame(width: rowIconSize, height: rowIconSize)
                Text(L10n.string("sidebar.newTab"))
                    .font(store.appearanceSettings.uiFont(size: fontSize, role: .body))
                Spacer()
            }
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 6 * uiScale)

            VStack(spacing: 4) {
                ForEach(space.todayTabs) { tab in
                    previewTabRow(tab: tab)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
        }
        .foregroundStyle(palette.primaryText)
    }

    private func previewTabRow(tab: BrowserTab) -> some View {
        let isSelected = space.activeTabID == tab.id
        let host = URLResolver.host(for: tab.isPinned ? (tab.homeURL ?? tab.url) : tab.url)
        let iconURL = tab.isPinned ? (tab.pinnedFaviconURL ?? tab.faviconURL) : tab.faviconURL

        return HStack(spacing: 8) {
            FaviconView(
                host: host,
                iconURL: iconURL,
                fallbackText: tab.displayTitle,
                size: rowIconSize,
                isDarkBackground: palette.isDarkTheme
            )
            SidebarTabTitleLabel(
                parts: tab.sidebarTitleDisplay(), emphasized: isSelected,
                dimmed: tab.isPinned && !store.isTabLoaded(tab.id), palette: palette,
                appearance: store.appearanceSettings, fontSize: fontSize
            )
            Spacer(minLength: 4)
            if isSelected && !tab.isPinned {
                Image(systemName: "xmark")
                    .font(store.appearanceSettings.uiSymbolFont(size: max(9.5, fontSize * 0.72), role: .heavy))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 18, height: 18)
                    .background(palette.primaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .padding(.vertical, 6 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? palette.activeSurfaceFill : .clear)
        )
    }

    /// 差し替え時に行がずれないよう、寸法と色は `FolderTreeView` の静止状態に合わせる。
    private func previewFolderTree(folder: TabFolder) -> AnyView {
        let isDark = palette.isDarkTheme
        let accent = folder.resolvedColor.accentColor(isDarkTheme: isDark)
        let pill = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return AnyView(
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    HStack(spacing: 7) {
                        FolderDisclosureTriangle(isExpanded: folder.isExpanded)
                            .fill(folder.resolvedColor.labelColor(isDarkTheme: isDark).opacity(0.9))
                            .frame(width: 8, height: 8)
                        Text(folder.name)
                            .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(palette.primaryText)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 13)
                    .padding(.vertical, 5 * uiScale)
                    .background(pill.fill(accent.opacity(isDark ? 0.16 : 0.19)))
                    .overlay(pill.strokeBorder(accent.opacity(isDark ? 0.45 : 0.60), lineWidth: 1))

                    Spacer(minLength: 4)
                }
                .padding(.leading, 6)
                .padding(.trailing, 7)
                .padding(.vertical, 2)

                if folder.isExpanded {
                    let childTabs = space.tabs(inFolder: folder.id)
                    let childFolders = space.childFolders(of: folder.id)
                    VStack(alignment: .leading, spacing: 4) {
                        if childTabs.isEmpty && childFolders.isEmpty {
                            Text(L10n.string("sidebar.emptyFolderHint"))
                                .font(store.appearanceSettings.uiFont(size: max(10, fontSize - 2.5), role: .body))
                                .foregroundStyle(palette.secondaryText.opacity(0.55))
                                .padding(.leading, 6)
                                .padding(.vertical, 3)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(childTabs) { tab in
                                    previewTabRow(tab: tab)
                                }
                            }
                            ForEach(childFolders) { sub in
                                previewFolderTree(folder: sub)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8.5)
                    .overlay(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(accent.opacity(isDark ? 0.80 : 0.88))
                            .frame(width: 2.5)
                            .padding(.vertical, 3)
                    }
                    .padding(.leading, 10)
                }
            }
        )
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
