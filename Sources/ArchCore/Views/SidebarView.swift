import AppKit
import SwiftUI

public struct SidebarView: View {
    @Bindable public var store: BrowserStore
    public var isFloatingOverlay: Bool
    public var drawerGestureState: LibraryDrawerGestureState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabFlightNamespace
    @State private var dragSession = SidebarDragSession()
    /// リアルタイム指追従スワイプおよび切替スライドの正規化進捗（`-1...1`、`0` で静止、#159）。
    @State private var spaceSwipeProgress: CGFloat = 0
    @State private var isInteractiveSwiping: Bool = false
    /// スワイプ確定・クリック・ショートカット切替時の着地アニメーション中に表示する元スペース。
    @State private var transitionSourceSpace: Space? = nil
    /// `transitionSourceSpace` が配置される側（`-1` 左側へ退場 / `+1` 右側へ退場）。
    @State private var transitionSourceSide: CGFloat = 0
    @State private var lastObservedSpaceID: UUID? = nil
    @State private var lastObservedSpaceIndex: Int = 0
    @State private var transitionCleanupTask: Task<Void, Never>? = nil

    public init(
        store: BrowserStore,
        isFloatingOverlay: Bool = false,
        drawerGestureState: LibraryDrawerGestureState? = nil
    ) {
        self.store = store
        self.isFloatingOverlay = isFloatingOverlay
        self.drawerGestureState = drawerGestureState
    }

    private var appearance: AppearanceSettings {
        store.appearanceSettings
    }

    private var fontSize: CGFloat {
        CGFloat(appearance.sidebarFontSize)
    }

    private var uiScale: CGFloat {
        CGFloat(appearance.uiScale) * 1.2
    }

    /// Sidebar tab & folder icon size matched cleanly to the sidebar text height.
    private var rowIconSize: CGFloat {
        max(13.0, (fontSize * 1.05).rounded())
    }

    private var palette: SidebarThemePalette {
        SidebarThemePalette(
            isDarkTheme: store.activeSpace.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        )
    }

    private var gridMetrics: (columns: Int, tileWidth: CGFloat, tileHeight: CGFloat, iconSize: CGFloat, spacing: CGFloat) {
        let colCount = max(2, min(4, appearance.favoriteColumns))
        let spacing: CGFloat = 7
        let rawScale = CGFloat(appearance.uiScale)
        let tileHeight = (colCount >= 4 ? 42.0 : (colCount == 3 ? 46.0 : 52.0)) * rawScale
        let iconSize = (colCount >= 4 ? 17.5 : (colCount == 3 ? 19.0 : 20.5)) * rawScale
        let contentWidth = max(120, store.sidebarWidth - 16)
        let tileWidth = (contentWidth - spacing * CGFloat(colCount - 1)) / CGFloat(colCount)
        return (colCount, tileWidth, tileHeight, iconSize, spacing)
    }

    private func syncDragMetrics() {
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
                                    .offset(x: spaceSwipeProgress * pageWidth)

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
                                    .offset(x: (adjacent.side + spaceSwipeProgress) * pageWidth)
                                    .allowsHitTesting(false)
                                }
                            }
                            .frame(width: pageWidth, alignment: .topLeading)
                            // スワイプ遷移中のみ左右のはみ出しをクリップし、静止時のタブ波紋 (halo) を維持する
                            .clippedIf(isInteractiveSwiping || abs(spaceSwipeProgress) > 0.001)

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
                        || store.isCommandBarPresented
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

    private var canSwipeToPreviousSpace: Bool {
        let activeSpaces = store.activeSpaces
        guard activeSpaces.count > 1,
              let idx = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) else { return false }
        return idx > 0
    }

    private var canSwipeToNextSpace: Bool {
        let activeSpaces = store.activeSpaces
        guard activeSpaces.count > 1,
              let idx = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) else { return false }
        return idx < activeSpaces.count - 1
    }

    private func activeSpaceContent(palette: SidebarThemePalette) -> some View {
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

    private func adjacentPreviewSpace(
        activeSpaces: [Space],
        activeIndex: Int
    ) -> (space: Space, side: CGFloat)? {
        if let source = transitionSourceSpace, abs(spaceSwipeProgress) > 0.001 {
            return (source, transitionSourceSide)
        }
        guard isInteractiveSwiping || abs(spaceSwipeProgress) > 0.001 else { return nil }
        if spaceSwipeProgress < -0.001, activeSpaces.indices.contains(activeIndex + 1) {
            return (activeSpaces[activeIndex + 1], 1)
        }
        if spaceSwipeProgress > 0.001, activeSpaces.indices.contains(activeIndex - 1) {
            return (activeSpaces[activeIndex - 1], -1)
        }
        return nil
    }

    private func handleInteractiveSwipe(_ event: SidebarSpaceSwipeEvent) {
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
                spaceSwipeProgress = 0
                drawerGestureState?.interactivePullProgress = min(1.0, max(0.0, progress))
                return
            }

            if drawerGestureState?.isInteractivePulling == true {
                drawerGestureState?.interactivePullProgress = 0
            }
            isInteractiveSwiping = true
            spaceSwipeProgress = progress

        case .ended(let targetOffset):
            let wasPullingDrawer = drawerGestureState?.isInteractivePulling == true
            if canPullDrawer && (wasPullingDrawer || targetOffset < 0) {
                isInteractiveSwiping = false
                spaceSwipeProgress = 0
                if targetOffset < 0 {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    store.dismissTransientPopovers()
                    store.activeLibrarySection = .history
                    withAnimation(reduceMotion ? nil : LibraryDrawerAnimation.curve) {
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

            let currentProgress = spaceSwipeProgress
            isInteractiveSwiping = false

            if targetOffset != 0 {
                let previousSpace = store.activeSpace
                if store.selectAdjacentSpace(offset: targetOffset) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    let newIndex = store.activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
                    lastObservedSpaceID = store.activeSpaceID
                    lastObservedSpaceIndex = newIndex

                    if reduceMotion {
                        transitionSourceSpace = nil
                        spaceSwipeProgress = 0
                    } else {
                        // 視覚座標を 1px も飛ばさず、新スペースの現在位置から 0 へスプリング着地させる (#159)
                        var noAnim = Transaction(animation: nil)
                        noAnim.disablesAnimations = true
                        withTransaction(noAnim) {
                            transitionSourceSpace = previousSpace
                            transitionSourceSide = targetOffset > 0 ? -1 : 1
                            spaceSwipeProgress = (targetOffset > 0 ? 1.0 : -1.0) + currentProgress
                        }
                        DispatchQueue.main.async {
                            guard !isInteractiveSwiping else { return }
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                spaceSwipeProgress = 0
                            }
                        }
                        scheduleTransitionCleanup()
                    }
                    return
                }
            }

            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
                spaceSwipeProgress = 0
            }

        case .cancelled:
            isInteractiveSwiping = false
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
                spaceSwipeProgress = 0
                drawerGestureState?.interactivePullProgress = 0
            }
        }
    }

    private func handleActiveSpaceChanged(to newID: UUID) {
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
            spaceSwipeProgress = 0
            return
        }

        let direction: CGFloat = newIndex > oldIndex ? 1 : -1
        var noAnim = Transaction(animation: nil)
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            transitionSourceSpace = oldSpace
            transitionSourceSide = -direction
            spaceSwipeProgress = direction
        }
        DispatchQueue.main.async {
            guard !isInteractiveSwiping else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                spaceSwipeProgress = 0
            }
        }
        scheduleTransitionCleanup()
    }

    private func scheduleTransitionCleanup() {
        transitionCleanupTask?.cancel()
        transitionCleanupTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, !isInteractiveSwiping else { return }
            transitionSourceSpace = nil
        }
    }

    // MARK: - Favorites Grid (Live Spring Reordering — Lifts Original Tile)

    private func favoritesGrid(palette: SidebarThemePalette) -> some View {
        let gm = gridMetrics
        let columns = Array(repeating: GridItem(.flexible(), spacing: gm.spacing), count: gm.columns)
        let tileHeight = gm.tileHeight
        let iconSize = gm.iconSize

        let projectedFavs = dragSession.projectedFavorites(base: store.sharedFavorites, store: store)

        return Group {
            if projectedFavs.isEmpty {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.surfaceFill.opacity(0.42))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(palette.primaryText.opacity(0.22))
                    )
                    .frame(height: tileHeight)
                    .overlay {
                        Text(L10n.string("sidebar.dropToAddToGrid"))
                            .font(store.appearanceSettings.uiFont(size: 11, role: .emphasis))
                            .foregroundStyle(palette.secondaryText)
                    }
            } else {
                LazyVGrid(columns: columns, spacing: gm.spacing) {
                    ForEach(projectedFavs) { tab in
                        let isSelected = store.activeTab?.id == tab.id
                        let isMultiSelected = store.isTabMultiSelected(tab.id)
                        let isLifted = dragSession.isDraggingTab(tab.id)

                        TabFeedbackScope { feedback in
                            favoriteTileContent(
                                tab: tab, feedback: feedback,
                                isSelected: isSelected,
                                tileHeight: tileHeight,
                                iconSize: iconSize,
                                palette: palette
                            )
                            .opacity(isLifted ? 0.24 : 1.0)
                            .overlay {
                                if isLifted {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.surfaceFill.opacity(0.32))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                                .foregroundStyle(palette.primaryText.opacity(0.28))
                                        )
                                        .allowsHitTesting(false)
                                } else if isMultiSelected {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.primaryText.opacity(0.32), lineWidth: 1.2)
                                        .allowsHitTesting(false)
                                }
                            }
                            .overlay {
                                if store.inlineRenamingTabID == tab.id {
                                    InlineRenameTextField(
                                        initialText: tab.displayTitle,
                                        fontSize: max(11, fontSize - 2),
                                        isDarkTheme: palette.isDarkTheme,
                                        onCommit: { newTitle in
                                            store.commitInlineTabRename(tabID: tab.id, newTitle: newTitle)
                                        },
                                        onCancel: {
                                            store.cancelInlineTabRename(tabID: tab.id)
                                        }
                                    )
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(palette.activeSurfaceFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } else if !isLifted {
                                    SidebarItemInteractionOverlay(
                                        dragSession: dragSession, feedback: feedback,
                                        onClick: { modifiers in
                                            store.handleTabClick(tab.id, modifiers: modifiers)
                                        },
                                        onDoubleClick: {
                                            store.presentRenameTab(tabID: tab.id)
                                        },
                                        onStartDrag: { itemFrame, cursor in
                                            let ids = store.effectiveActionTabIDs(for: tab.id)
                                            let visual = DraggedTabVisual(
                                                tabID: tab.id,
                                                title: tab.displayTitle,
                                                host: URLResolver.host(for: tab.homeURL ?? tab.url),
                                                iconURL: tab.pinnedFaviconURL ?? tab.faviconURL,
                                                count: ids.count,
                                                isDarkBackground: palette.isDarkTheme,
                                                startedAsTile: true
                                            )
                                            dragSession.beginTabDrag(
                                                ids: ids,
                                                visual: visual,
                                                store: store,
                                                itemFrameInSidebar: itemFrame,
                                                cursorInSidebar: cursor
                                            )
                                            return true
                                        }
                                    )
                                }
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            let tileMuted = store.isTabMuted(tab.id)
                            let tileAudible = store.isTabPlayingAudio(tab.id)
                            if (tileAudible || tileMuted) && !isLifted && store.inlineRenamingTabID != tab.id {
                                Button {
                                    store.toggleMuteTab(tab.id)
                                } label: {
                                    Image(systemName: tileMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(tileMuted ? palette.secondaryText : palette.primaryText)
                                        .frame(width: 18, height: 18)
                                        .background(
                                            palette.isDarkTheme ? Color.black.opacity(0.55) : Color.white.opacity(0.86),
                                            in: Circle()
                                        )
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .padding(3)
                                .help(tileMuted ? "ミュートを解除" : "タブをミュート")
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if let profile = store.sessionProfile(for: tab), !isLifted {
                                Circle()
                                    .fill(profile.color.color)
                                    .frame(width: 7, height: 7)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(palette.isDarkTheme ? Color.black.opacity(0.6) : Color.white.opacity(0.9), lineWidth: 1)
                                    )
                                    .padding(5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                        .help(tab.displayTitle)
                        .themedContextMenu(
                            theme: { ThemedContextMenuTheme.from(store: store) },
                            entries: { SidebarTabContextMenuBuilder.entries(store: store, tab: tab, palette: palette) }
                        )
                    }
                }
                .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            }
        }
        // 並べ替え中の表示範囲を制限しつつ、外周の波紋に余白を残す。
        .clipShape(Rectangle().inset(by: -10))
    }

    private func favoriteTileContent(tab: BrowserTab, feedback: TabFeedback, isSelected: Bool, tileHeight: CGFloat, iconSize: CGFloat, palette: SidebarThemePalette) -> some View {
        FavoriteTileCardView(
            host: URLResolver.host(for: tab.homeURL ?? tab.url),
            iconURL: tab.pinnedFaviconURL ?? tab.faviconURL,
            fallbackText: tab.displayTitle,
            isSelected: isSelected,
            tileHeight: tileHeight,
            iconSize: iconSize,
            palette: palette,
            feedback: feedback,
            pulseToken: store.tabPulseToken(for: tab.id),
            isPulseActive: store.isTabPulseActive(tab.id)
        )
    }

    // MARK: - Pinned Section & Folders (Zero AnyView Type Erasure)

    private func pinnedSection(palette: SidebarThemePalette) -> some View {
        let topPinned = dragSession.projectedPinnedTabs(
            base: store.activeSpace.topLevelPinnedTabs,
            folderID: nil,
            store: store
        )
        let rootFolders = store.activeSpace.childFolders(of: nil)

        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(topPinned) { tab in
                    SidebarTabRowView(
                        store: store,
                        dragSession: dragSession,
                        tab: tab,
                        section: .pinned(folderID: nil),
                        indentLevel: 0,
                        fontSize: fontSize,
                        rowIconSize: rowIconSize,
                        uiScale: uiScale,
                        sidebarWidth: store.sidebarWidth,
                        palette: palette,
                        tabFlightNamespace: tabFlightNamespace
                    )
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(SidebarDragSpace.name))
            } action: { frame in
                dragSession.pinnedTopTabsFrame = frame
            }

            ForEach(rootFolders) { folder in
                FolderTreeView(
                    store: store,
                    dragSession: dragSession,
                    folder: folder,
                    depth: 0,
                    fontSize: fontSize,
                    iconSize: rowIconSize,
                    uiScale: uiScale,
                    sidebarWidth: store.sidebarWidth,
                    palette: palette,
                    tabFlightNamespace: tabFlightNamespace
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: dragSession.isDragging ? 24 : 0, alignment: .topLeading)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
    }

    // MARK: - Divider, New Tab, and Today Tabs

    private func todayDivider(palette: SidebarThemePalette) -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(palette.secondaryText.opacity(0.22))
                .frame(height: 1)

            if !store.activeSpace.todayTabs.isEmpty {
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

    private func newTabButton(palette: SidebarThemePalette) -> some View {
        Button {
            store.presentCommandBar(mode: .newTab)
        } label: {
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
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func todaySection(palette: SidebarThemePalette) -> some View {
        let todayTabs = dragSession.projectedTodayTabs(base: store.activeSpace.todayTabs, store: store)

        return VStack(spacing: 4) {
            ForEach(todayTabs) { tab in
                SidebarTabRowView(
                    store: store,
                    dragSession: dragSession,
                    tab: tab,
                    section: .today,
                    indentLevel: 0,
                    fontSize: fontSize,
                    rowIconSize: rowIconSize,
                    uiScale: uiScale,
                    sidebarWidth: store.sidebarWidth,
                    palette: palette,
                    tabFlightNamespace: tabFlightNamespace
                )
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .top)
                            .combined(with: .opacity)
                            .combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .opacity
                    )
                )
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
        .animation(reduceMotion || dragSession.isDragging ? nil : .spring(response: 0.27, dampingFraction: 0.88),
                   value: todayTabs.map(\.id))
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
    }


    /// Shows the bottom-bar space indicator dots/pill only when more than one active Space exists (#66).
    nonisolated public static func shouldShowSpaceIndicator(activeSpaceCount: Int) -> Bool {
        activeSpaceCount > 1
    }

    /// サイドバー下部のスペースインジケーター（非選択ドット＋スライド移動する白い選択ピル）の幾何計算 (#143)。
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

    // MARK: - Bottom Bar (Left: History Drawer, Center: Centered Spaces, Right: New Space +)

    private func bottomArcBar(palette: SidebarThemePalette) -> some View {
        ZStack {
            if Self.shouldShowSpaceIndicator(activeSpaceCount: store.activeSpaces.count) {
                let activeSpaces = store.activeSpaces
                let count = activeSpaces.count
                let activeIndex = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
                let totalWidth = SpaceIndicatorLayout.totalWidth(count: count)
                let continuousIdx = SpaceIndicatorLayout.continuousActiveIndex(
                    activeIndex: activeIndex,
                    swipeProgress: spaceSwipeProgress,
                    count: count
                )

                ZStack(alignment: .leading) {
                    // 非選択ドット（スペース色は反映せず白系モノトーンで統一、スワイプ進捗に連動遷移）
                    ForEach(Array(activeSpaces.enumerated()), id: \.element.id) { index, _ in
                        Circle()
                            .fill(palette.secondaryText.opacity(0.55))
                            .frame(width: SpaceIndicatorLayout.dotWidth, height: SpaceIndicatorLayout.dotWidth)
                            .opacity(SpaceIndicatorLayout.interpolatedDotOpacity(at: index, continuousActiveIndex: continuousIdx))
                            .scaleEffect(SpaceIndicatorLayout.interpolatedDotScale(at: index, continuousActiveIndex: continuousIdx))
                            .offset(x: SpaceIndicatorLayout.interpolatedDotMinX(at: index, continuousActiveIndex: continuousIdx, count: count))
                            .allowsHitTesting(false)
                    }

                    // スワイプ・切替にリアルタイム連動して左右へ滑らかにスライドする常駐の白い選択ピル (#143, #159)
                    Capsule()
                        .fill(palette.primaryText.opacity(0.92))
                        .frame(width: SpaceIndicatorLayout.pillWidth, height: SpaceIndicatorLayout.dotWidth)
                        .offset(x: SpaceIndicatorLayout.interpolatedPillMinX(continuousActiveIndex: continuousIdx, count: count))
                        .allowsHitTesting(false)

                    // クリック・右クリック用ヒット領域
                    HStack(spacing: SpaceIndicatorLayout.slotSpacing) {
                        ForEach(Array(activeSpaces.enumerated()), id: \.element.id) { index, space in
                            let slotW = SpaceIndicatorLayout.slotWidth(at: index, activeIndex: activeIndex)
                            Button {
                                store.selectSpace(space.id)
                            } label: {
                                Color.clear
                                    .frame(width: slotW, height: SpaceIndicatorLayout.barHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("\(space.name) (Isolated Cookies)")
                            .themedContextMenu(
                                theme: { ThemedContextMenuTheme.from(store: store) },
                                entries: {
                                    var items: [ThemedContextMenuEntry] = [
                                        .item(L10n.string("context.editSpace"), systemImage: "slider.horizontal.3") {
                                            store.editingSpaceID = space.id
                                            store.isSpaceEditorPresented = true
                                        }
                                    ]
                                    if store.activeSpaces.count > 1 {
                                        items.append(.divider)
                                        items.append(
                                            .item(L10n.string("context.archiveSpace"), systemImage: "archivebox") {
                                                store.archiveSpace(space.id)
                                            }
                                        )
                                        items.append(
                                            .item(L10n.string("context.deleteSpace"), systemImage: "trash", isDestructive: true) {
                                                store.deleteSpace(space.id)
                                            }
                                        )
                                    }
                                    return items
                                }
                            )
                        }
                    }
                }
                .frame(width: totalWidth, height: SpaceIndicatorLayout.barHeight, alignment: .leading)
                .padding(.horizontal, 28)
            }

            HStack(spacing: 4) {
                SidebarLibraryDrawerButtonView(store: store, uiScale: uiScale, palette: palette)

                if !store.downloads.isEmpty {
                    Button {
                        store.openDownloadsLibrary()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: store.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(store.appearanceSettings.uiSymbolFont(size: 12 * uiScale, role: .emphasis))
                                .foregroundStyle(store.activeDownloadCount > 0 ? Color.accentColor : palette.secondaryText)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                            if store.activeDownloadCount > 0 {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: -1, y: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("sidebar.help.downloads"))
                }

                Spacer()

                Button {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                        .font(store.appearanceSettings.uiSymbolFont(size: 12.5 * uiScale, role: .emphasis))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("sidebar.help.newSpace"))
            }
        }
        .frame(height: 24)
        .padding(.horizontal, 2)
        .background(WindowDragRegionView())
    }
}

/// スワイプ・スライド遷移中に隣接／退場スペースを軽量プレビュー描画するビュー (#159)。
private struct SidebarSpacePreviewColumnView: View {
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
                        ForEach(topPinned) { tab in
                            previewTabRow(tab: tab, indent: 0)
                        }
                        ForEach(rootFolders) { folder in
                            previewFolderTree(folder: folder, depth: 0)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Rectangle()
                    .fill(palette.secondaryText.opacity(0.22))
                    .frame(height: 1)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 2)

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
                    previewTabRow(tab: tab, indent: 0)
                }
            }
        }
        .foregroundStyle(palette.primaryText)
    }

    private func previewTabRow(tab: BrowserTab, indent: Int) -> some View {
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
            Text(tab.sidebarRowTitle())
                .font(store.appearanceSettings.uiFont(size: fontSize, role: isSelected ? .emphasis : .body))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(isSelected ? palette.primaryText : palette.primaryText.opacity(0.86))
            Spacer(minLength: 4)
        }
        .padding(.leading, CGFloat(8 + indent * 14))
        .padding(.trailing, 7)
        .padding(.vertical, 6 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? palette.activeSurfaceFill : .clear)
        )
    }

    private func previewFolderTree(folder: TabFolder, depth: Int) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: folder.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: max(8.5, fontSize - 4.5), weight: .semibold))
                        .foregroundStyle(folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme))
                        .frame(width: 10)
                    ArcFolderIconView(
                        isOpen: folder.isExpanded,
                        size: rowIconSize + 1
                    )
                    .foregroundStyle(folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme))
                    Text(folder.name)
                        .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                        .foregroundStyle(folder.resolvedColor.labelColor(isDarkTheme: palette.isDarkTheme))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.leading, CGFloat(8 + depth * 14))
                .padding(.vertical, 5 * uiScale)

                if folder.isExpanded {
                    ForEach(space.tabs(inFolder: folder.id)) { tab in
                        previewTabRow(tab: tab, indent: depth + 1)
                    }
                    ForEach(space.childFolders(of: folder.id)) { sub in
                        previewFolderTree(folder: sub, depth: depth + 1)
                    }
                }
            }
        )
    }
}

/// ライブラリドロワー開閉状態の観測を `SidebarView` 本体から分離するための小サブビュー (#157)。
private struct SidebarLibraryDrawerButtonView: View {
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

/// Material Design Icons の broom (Apache-2.0)。SVG の座標を SwiftUI Path に変換。
/// https://pictogrammers.com/library/mdi/icon/broom/
private struct BroomIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 19.36, y: 2.72))
        path.addLine(to: CGPoint(x: 20.78, y: 4.14))
        path.addLine(to: CGPoint(x: 15.06, y: 9.85))
        path.addCurve(to: CGPoint(x: 15.38, y: 14.44),
                      control1: CGPoint(x: 16.13, y: 11.39), control2: CGPoint(x: 16.28, y: 13.24))
        path.addLine(to: CGPoint(x: 9.06, y: 8.12))
        path.addCurve(to: CGPoint(x: 13.65, y: 8.44),
                      control1: CGPoint(x: 10.26, y: 7.22), control2: CGPoint(x: 12.11, y: 7.37))
        path.closeSubpath()

        path.move(to: CGPoint(x: 5.93, y: 17.57))
        path.addCurve(to: CGPoint(x: 2.35, y: 10.92),
                      control1: CGPoint(x: 3.92, y: 15.56), control2: CGPoint(x: 2.69, y: 13.16))
        path.addLine(to: CGPoint(x: 7.23, y: 8.83))
        path.addLine(to: CGPoint(x: 14.67, y: 16.27))
        path.addLine(to: CGPoint(x: 12.58, y: 21.15))
        path.addCurve(to: CGPoint(x: 5.93, y: 17.57),
                      control1: CGPoint(x: 10.34, y: 20.81), control2: CGPoint(x: 7.94, y: 19.58))
        path.closeSubpath()

        return path.applying(
            CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        )
    }
}
