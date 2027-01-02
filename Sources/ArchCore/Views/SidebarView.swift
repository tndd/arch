import AppKit
import SwiftUI

public struct SidebarView: View {
    @Bindable public var store: BrowserStore
    public var isFloatingOverlay: Bool
    public var drawerGestureState: LibraryDrawerGestureState?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Namespace internal var tabFlightNamespace
    @State internal var dragSession = SidebarDragSession()
    /// リアルタイム指追従スワイプおよび切替スライドの正規化進捗（`-1...1`、`0` で静止、#159）。
    @State internal var swipe = SidebarSwipeState()
    @State internal var isInteractiveSwiping: Bool = false
    /// スワイプ確定・クリック・ショートカット切替時の着地アニメーション中に表示する元スペース。
    @State internal var transitionSourceSpace: Space? = nil
    /// `transitionSourceSpace` が配置される側（`-1` 左側へ退場 / `+1` 右側へ退場）。
    @State internal var transitionSourceSide: CGFloat = 0
    @State internal var lastObservedSpaceID: UUID? = nil
    @State internal var lastObservedSpaceIndex: Int = 0
    @State internal var transitionCleanupTask: Task<Void, Never>? = nil

    public init(
        store: BrowserStore,
        isFloatingOverlay: Bool = false,
        drawerGestureState: LibraryDrawerGestureState? = nil
    ) {
        self.store = store
        self.isFloatingOverlay = isFloatingOverlay
        self.drawerGestureState = drawerGestureState
    }

    internal var appearance: AppearanceSettings {
        store.appearanceSettings
    }

    internal var fontSize: CGFloat {
        CGFloat(appearance.sidebarFontSize)
    }

    internal var uiScale: CGFloat {
        CGFloat(appearance.uiScale) * 1.2
    }

    /// Sidebar tab & folder icon size matched cleanly to the sidebar text height.
    internal var rowIconSize: CGFloat {
        max(13.0, (fontSize * 1.05).rounded())
    }

    internal var palette: SidebarThemePalette {
        SidebarThemePalette(
            isDarkTheme: store.activeSpace.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        )
    }

    internal var gridMetrics: (columns: Int, tileWidth: CGFloat, tileHeight: CGFloat, iconSize: CGFloat, spacing: CGFloat) {
        let colCount = max(2, min(4, appearance.favoriteColumns))
        let spacing: CGFloat = 7
        let rawScale = CGFloat(appearance.uiScale)
        let tileHeight = (colCount >= 4 ? 42.0 : (colCount == 3 ? 46.0 : 52.0)) * rawScale
        let iconSize = (colCount >= 4 ? 17.5 : (colCount == 3 ? 19.0 : 20.5)) * rawScale
        let contentWidth = max(120, store.sidebarWidth - 16)
        let tileWidth = (contentWidth - spacing * CGFloat(colCount - 1)) / CGFloat(colCount)
        return (colCount, tileWidth, tileHeight, iconSize, spacing)
    }

    internal func syncDragMetrics() {
        let gm = gridMetrics
        let tileSize = CGSize(width: gm.tileWidth, height: gm.tileHeight)
        let rowW = max(120, store.sidebarWidth - 16)
        if dragSession.gridColumns != gm.columns { dragSession.gridColumns = gm.columns }
        if dragSession.gridSpacing != gm.spacing { dragSession.gridSpacing = gm.spacing }
        if dragSession.gridTileSize != tileSize { dragSession.gridTileSize = tileSize }
        if dragSession.gridIconSize != gm.iconSize { dragSession.gridIconSize = gm.iconSize }
        if dragSession.rowWidth != rowW { dragSession.rowWidth = rowW }
        if dragSession.rowIconSize != rowIconSize { dragSession.rowIconSize = rowIconSize }
        if dragSession.sidebarFontSize != fontSize { dragSession.sidebarFontSize = fontSize }
        if dragSession.rowSpacing != 4 { dragSession.rowSpacing = 4 }
    }

    public var body: some View {
        let p = palette

        ZStack(alignment: .topLeading) {
            VStack(spacing: 8 * uiScale) {
                // Isolated header observer (canGoBack/canGoForward/isLoading ticks stay local)
                SidebarHeaderBarView(store: store, uiScale: uiScale, secondaryText: p.secondaryText)
                    .padding(.leading, isFloatingOverlay && !store.isFullScreen ? -4 : 0)

                // Isolated URL bar observer (blockedCount/translation/site control stays local)
                SidebarURLBarView(
                    store: store,
                    fontSize: fontSize,
                    uiScale: uiScale,
                    palette: p
                )

                GeometryReader { scrollGeo in
                    // スクロール領域だけを広げ、タブの位置とヒット領域を保ったまま波紋を描く。
                    let halo = EdgeInsets(top: 7, leading: 7, bottom: 0, trailing: 7)
                    let pageWidth = max(120, scrollGeo.size.width)
                    let activeSpaces = store.activeSpaces
                    let activeIndex = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            if !store.sharedFavorites.isEmpty || dragSession.isDraggingTabs {
                                favoritesGrid(palette: p)
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named(SidebarDragSpace.name))
                                    } action: { frame in
                                        dragSession.gridSectionFrame = frame
                                    }
                                    .onDisappear {
                                        dragSession.gridSectionFrame = .zero
                                    }
                            }

                            // スペース固有領域のみが左右に指追従スライドする（お気に入りグリッドは固定、#159）
                            ZStack(alignment: .topLeading) {
                                activeSpaceContent(palette: p)
                                    .modifier(SidebarSwipeOffset(swipe: swipe, side: 0, pageWidth: pageWidth))

                                if let adjacent = adjacentPreviewSpace(
                                    activeSpaces: activeSpaces,
                                    activeIndex: activeIndex
                                ) {
                                    SidebarSpacePreviewColumnView(
                                        store: store,
                                        space: adjacent.space,
                                        fontSize: fontSize,
                                        rowIconSize: rowIconSize,
                                        uiScale: uiScale,
                                        palette: SidebarThemePalette(
                                            isDarkTheme: adjacent.space.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
                                        )
                                    )
                                    .frame(width: pageWidth, alignment: .topLeading)
                                    .modifier(SidebarSwipeOffset(swipe: swipe, side: adjacent.side, pageWidth: pageWidth))
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                            }
                            .frame(width: pageWidth, alignment: .topLeading)
                            // スペースの切り替えで行に追加・削除の演出がかかると、旧行が残って着地時にちらつく (#200)。
                            .transaction(value: store.activeSpaceID) { transaction in
                                transaction.animation = nil
                                transaction.disablesAnimations = true
                            }
                            // 条件分岐で行を作り直さず、静止中はタブの波紋まで表示する (#200)。
                            .clipShape(Rectangle().inset(by: isInteractiveSwiping || swipe.direction != 0 ? 0 : -halo.leading))

                            Spacer(minLength: 24)
                        }
                        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
                        .animation(reduceMotion || dragSession.isDragging ? nil : .easeInOut(duration: 0.18),
                                   value: store.activeTab?.id)
                        .frame(minHeight: scrollGeo.size.height, alignment: .top)
                        .contentShape(Rectangle())
                        .themedContextMenu(
                            theme: { ThemedContextMenuTheme.from(store: store) },
                            entries: { SpaceMenu.entries(store: store, header: false) }
                        )
                        .padding(halo)
                    }
                    .padding(.horizontal, -halo.leading)
                    .padding(.top, -halo.top)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(SidebarDragSpace.name))
                    } action: { frame in
                        dragSession.scrollAreaFrame = frame
                    }
                }

                BackgroundVideoControls(store: store)
                bottomArcBar(palette: p)
            }
            // In floating windowed mode, compensate for the floating card's 4pt outer inset so
            // SidebarHeaderBarView aligns identically with native macOS traffic lights (x: 8, y: 6).
            .padding(.horizontal, 8)
            .padding(.top, (isFloatingOverlay && !store.isFullScreen) ? 2 : 6)
            .padding(.bottom, 8)
            .frame(width: store.sidebarWidth)
            .foregroundStyle(p.primaryText)

            if dragSession.isDragging {
                SidebarFloatingDragOverlay(
                    store: store,
                    dragSession: dragSession,
                    palette: p
                )
                .zIndex(50)
            }
        }
        .frame(width: store.sidebarWidth)
        .coordinateSpace(name: SidebarDragSpace.name)
        .background(
            SidebarDragHostRepresentable(
                dragSession: dragSession,
                canSwipePrev: canSwipeToPreviousSpace,
                canSwipeNext: canSwipeToNextSpace,
                canPullLeadingDrawer: !canSwipeToPreviousSpace && !isFloatingOverlay && drawerGestureState != nil,
                isSwipeSuspendedProvider: { [store] in
                    store.isHistoryDrawerPresented
                        || store.isSpaceEditorPresented
                        || store.isSiteControlPresented
                },
                onInteractiveSwipe: { event in
                    handleInteractiveSwipe(event)
                }
            )
        )
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            dragSession.sidebarSize = size
            syncDragMetrics()
        }
        .onAppear {
            syncDragMetrics()
            lastObservedSpaceID = store.activeSpaceID
            lastObservedSpaceIndex = store.activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
        }
        .onDisappear {
            transitionCleanupTask?.cancel()
            transitionCleanupTask = nil
        }
        .onChange(of: store.activeSpaceID) { _, newID in
            handleActiveSpaceChanged(to: newID)
        }
        .onChange(of: store.sidebarWidth) { _, _ in syncDragMetrics() }
        .onChange(of: appearance.favoriteColumns) { _, _ in syncDragMetrics() }
        .onChange(of: appearance.sidebarFontSize) { _, _ in syncDragMetrics() }
        .onChange(of: appearance.uiScale) { _, _ in syncDragMetrics() }
    }

    internal var canSwipeToPreviousSpace: Bool {
        let activeSpaces = store.activeSpaces
        guard activeSpaces.count > 1,
              let idx = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) else { return false }
        return idx > 0
    }

    internal var canSwipeToNextSpace: Bool {
        let activeSpaces = store.activeSpaces
        guard activeSpaces.count > 1,
              let idx = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) else { return false }
        return idx < activeSpaces.count - 1
    }

    internal func activeSpaceContent(palette: SidebarThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Isolated space header (local hover state, click to collapse/expand pinned section)
            SidebarSpaceHeaderRowView(
                store: store,
                fontSize: fontSize,
                uiScale: uiScale,
                palette: palette
            )
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(SidebarDragSpace.name))
            } action: { frame in
                dragSession.pinnedHeaderFrame = frame
            }

            let hasPinnedContent = !store.activeSpace.topLevelPinnedTabs.isEmpty
                || !store.activeSpace.childFolders(of: nil).isEmpty
            if (!store.activeSpace.isPinnedSectionCollapsed && hasPinnedContent) || dragSession.isDragging {
                pinnedSection(palette: palette)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(SidebarDragSpace.name))
                    } action: { frame in
                        dragSession.pinnedSectionFrame = frame
                    }
                    .onDisappear {
                        dragSession.pinnedSectionFrame = .zero
                        dragSession.pinnedTopTabsFrame = .zero
                    }
            }

            todayDivider(palette: palette)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(SidebarDragSpace.name))
                } action: { frame in
                    dragSession.todayDividerFrame = frame
                }

            newTabButton(palette: palette)

            todaySection(palette: palette)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(SidebarDragSpace.name))
                } action: { frame in
                    dragSession.todaySectionFrame = frame
                }
        }
    }

    internal func adjacentPreviewSpace(
        activeSpaces: [Space],
        activeIndex: Int
    ) -> (space: Space, side: CGFloat)? {
        if let source = transitionSourceSpace, swipe.direction != 0 {
            return (source, transitionSourceSide)
        }
        guard isInteractiveSwiping || swipe.direction != 0 else { return nil }
        if swipe.direction < 0, activeSpaces.indices.contains(activeIndex + 1) {
            return (activeSpaces[activeIndex + 1], 1)
        }
        if swipe.direction > 0, activeSpaces.indices.contains(activeIndex - 1) {
            return (activeSpaces[activeIndex - 1], -1)
        }
        return nil
    }

    internal func handleInteractiveSwipe(_ event: SidebarSpaceSwipeEvent) {
        let canPullDrawer = !canSwipeToPreviousSpace && !isFloatingOverlay && drawerGestureState != nil

        switch event {
        case .changed(let progress):
            transitionCleanupTask?.cancel()
            transitionCleanupTask = nil
            transitionSourceSpace = nil

            // 左端スペースからさらに右方向へスワイプしたときは履歴ドロワーを指追従で引き出す
            if canPullDrawer && progress > 0 {
                if store.activeLibrarySection != .history {
                    store.activeLibrarySection = .history
                }
                isInteractiveSwiping = false
                swipe.progress = 0
                store.deferHistoryDrawerTitles()
                drawerGestureState?.interactivePullProgress = min(1.0, max(0.0, progress))
                return
            }

            if drawerGestureState?.isInteractivePulling == true {
                drawerGestureState?.interactivePullProgress = 0
            }
            isInteractiveSwiping = true
            swipe.progress = progress

        case .ended(let targetOffset):
            let wasPullingDrawer = drawerGestureState?.isInteractivePulling == true
            if canPullDrawer && (wasPullingDrawer || targetOffset < 0) {
                isInteractiveSwiping = false
                swipe.progress = 0
                if targetOffset < 0 {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    store.dismissTransientPopovers()
                    store.isCommandBarPresented = false
                    store.activeLibrarySection = .history
                    withAnimation(reduceMotion ? nil : LibraryDrawerAnimation.historySlide) {
                        store.isHistoryDrawerPresented = true
                        drawerGestureState?.interactivePullProgress = 0
                    }
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        drawerGestureState?.interactivePullProgress = 0
                    }
                }
                return
            }

            let currentProgress = swipe.progress
            isInteractiveSwiping = false

            if targetOffset != 0 {
                let previousSpace = store.activeSpace
                if store.selectAdjacentSpace(offset: targetOffset) {
                    // 入力中の検索は維持し、移動元のタブやフォルダを対象にした操作だけ閉じる。
                    if store.isCommandBarPresented && store.commandBarMode != .newTab {
                        store.isCommandBarPresented = false
                    }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    let newIndex = store.activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
                    lastObservedSpaceID = store.activeSpaceID
                    lastObservedSpaceIndex = newIndex

                    if reduceMotion {
                        transitionSourceSpace = nil
                        swipe.progress = 0
                    } else {
                        // 視覚座標を 1px も飛ばさず、新スペースの現在位置から 0 へスプリング着地させる (#159)
                        var noAnim = Transaction(animation: nil)
                        noAnim.disablesAnimations = true
                        withTransaction(noAnim) {
                            transitionSourceSpace = previousSpace
                            transitionSourceSide = targetOffset > 0 ? -1 : 1
                            swipe.progress = (targetOffset > 0 ? 1.0 : -1.0) + currentProgress
                        }
                        DispatchQueue.main.async {
                            guard !isInteractiveSwiping else { return }
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                swipe.progress = 0
                            }
                        }
                        scheduleTransitionCleanup()
                    }
                    return
                }
            }

            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
                swipe.progress = 0
            }

        case .cancelled:
            isInteractiveSwiping = false
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
                swipe.progress = 0
                drawerGestureState?.interactivePullProgress = 0
            }
        }
    }

    internal func handleActiveSpaceChanged(to newID: UUID) {
        guard newID != lastObservedSpaceID else { return }
        let activeSpaces = store.activeSpaces
        let newIndex = activeSpaces.firstIndex(where: { $0.id == newID }) ?? 0
        let oldID = lastObservedSpaceID
        let oldIndex = lastObservedSpaceIndex
        lastObservedSpaceID = newID
        lastObservedSpaceIndex = newIndex

        guard !reduceMotion,
              let oldID,
              let oldSpace = store.spaces.first(where: { $0.id == oldID }),
              oldIndex != newIndex else {
            transitionSourceSpace = nil
            swipe.progress = 0
            return
        }

        let direction: CGFloat = newIndex > oldIndex ? 1 : -1
        var noAnim = Transaction(animation: nil)
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            transitionSourceSpace = oldSpace
            transitionSourceSide = -direction
            swipe.progress = direction
        }
        DispatchQueue.main.async {
            guard !isInteractiveSwiping else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                swipe.progress = 0
            }
        }
        scheduleTransitionCleanup()
    }

    internal func scheduleTransitionCleanup() {
        transitionCleanupTask?.cancel()
        transitionCleanupTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, !isInteractiveSwiping else { return }
            transitionSourceSpace = nil
        }
    }

    // MARK: - Favorites Grid (Live Spring Reordering — Lifts Original Tile)

    /// Shows the bottom-bar space indicator dots/pill only when more than one active Space exists (#66).
    nonisolated public static func shouldShowSpaceIndicator(activeSpaceCount: Int) -> Bool {
        activeSpaceCount > 1
    }

    // MARK: - Bottom Bar (Left: History Drawer, Center: Centered Spaces, Right: New Space +)
}
