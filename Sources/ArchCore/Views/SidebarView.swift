import AppKit
import SwiftUI

public struct SidebarView: View {
    @Bindable public var store: BrowserStore
    public var isFloatingOverlay: Bool
    public var drawerGestureState: LibraryDrawerGestureState?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State internal var dragSession = SidebarDragSession()
    /// メインウィンドウでは背景と共有し、単体で表示する時は自前の状態を使う。
    @Environment(SidebarSwipeState.self) private var sharedSwipe: SidebarSwipeState?
    @State private var ownSwipe = SidebarSwipeState()
    @State internal var lastObservedSpaceID: UUID? = nil
    @State internal var lastObservedSpaceIndex: Int = 0

    public init(
        store: BrowserStore,
        isFloatingOverlay: Bool = false,
        drawerGestureState: LibraryDrawerGestureState? = nil
    ) {
        self.store = store
        self.isFloatingOverlay = isFloatingOverlay
        self.drawerGestureState = drawerGestureState
    }

    internal var swipe: SidebarSwipeState {
        sharedSwipe ?? ownSwipe
    }

    internal var appearance: AppearanceSettings {
        store.appearanceSettings
    }

    internal var fontSize: CGFloat {
        appearance.sidebarRowFontSize
    }

    internal var uiScale: CGFloat {
        appearance.sidebarUIScale
    }

    internal var rowIconSize: CGFloat {
        appearance.sidebarRowIconSize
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
                            SidebarSpacePager(
                                store: store,
                                dragSession: dragSession,
                                swipe: swipe,
                                spaceIDs: store.activeSpaces.map(\.id)
                            )
                            // 高さはスペースごとに違う。タブの切り替え用の動きを重ねない。
                            .transaction(value: store.activeSpaceID) { $0.animation = nil }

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
                canPullLeadingDrawer: canPullDrawer,
                isSwipeSuspendedProvider: { [store] in
                    store.isHistoryDrawerPresented
                        || store.isSpaceEditorPresented
                        || store.isSiteControlPresented
                },
                leadingDrawerTravel: LibraryDrawerAnimation.travel(of: .history),
                swipeOrigin: { [swipe, drawerGestureState] in
                    // 閉じている途中のパネルに触れ直した時は、その位置から引き出す。
                    if canPullDrawer, let openness = drawerGestureState?.openness, openness > 0 {
                        return openness / drawerPullScale
                    }
                    return swipe.currentOffset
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
            swipe.rest(on: store.activeSpaceID)
            lastObservedSpaceID = store.activeSpaceID
            lastObservedSpaceIndex = store.activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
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

    /// 左端のスペースでは、さらに右へのスワイプで履歴を引き出す。
    private var canPullDrawer: Bool {
        !canSwipeToPreviousSpace && !isFloatingOverlay && drawerGestureState != nil
    }

    /// サイドバー幅を 1 とした指の移動量を、履歴の開き具合に直す。パネルの端が指と同じ距離だけ動く。
    private var drawerPullScale: CGFloat {
        store.sidebarWidth / LibraryDrawerAnimation.travel(of: .history)
    }

    internal func handleInteractiveSwipe(_ event: SidebarSpaceSwipeEvent) {
        switch event {
        case .changed(let progress):
            // 左端スペースからさらに右方向へスワイプしたときは履歴ドロワーを指追従で引き出す
            if canPullDrawer && progress > 0 {
                if store.activeLibrarySection != .history {
                    store.activeLibrarySection = .history
                }
                if swipe.isMoving { swipe.rest(on: store.activeSpaceID) }
                store.deferHistoryDrawerTitles()
                drawerGestureState?.pull(to: progress * drawerPullScale)
                return
            }

            if drawerGestureState?.isPulling == true { drawerGestureState?.settle(open: false) }
            swipe.follow(progress: progress, toward: neighborSpaceID(for: progress))

        case .ended(let targetOffset, let velocity):
            let wasPullingDrawer = drawerGestureState?.isPulling == true
            if canPullDrawer && (wasPullingDrawer || targetOffset < 0) {
                swipe.rest(on: store.activeSpaceID)
                drawerGestureState?.settle(
                    open: targetOffset < 0, velocity: velocity * drawerPullScale,
                    response: LibraryDrawerAnimation.releaseResponse
                )
                if targetOffset < 0 {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    store.dismissTransientPopovers()
                    store.isCommandBarPresented = false
                    store.activeLibrarySection = .history
                    store.isHistoryDrawerPresented = true
                }
                return
            }

            guard targetOffset != 0, let destination = neighborSpaceID(for: CGFloat(-targetOffset)) else {
                returnHome(velocity: velocity)
                return
            }
            lastObservedSpaceID = destination
            lastObservedSpaceIndex = store.activeSpaces.firstIndex(where: { $0.id == destination }) ?? 0
            // 先に着地を始める。切り替えの処理を待つと、指を離した瞬間に画面が止まる (#200)。
            if reduceMotion {
                swipe.rest(on: destination)
            } else {
                swipe.land(on: destination, direction: CGFloat(targetOffset), velocity: velocity)
            }
            store.selectSpace(destination)
            // 入力中の検索は維持し、移動元のタブやフォルダを対象にした操作だけ閉じる。
            if store.isCommandBarPresented && store.commandBarMode != .newTab {
                store.isCommandBarPresented = false
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)

        case .cancelled:
            returnHome(velocity: 0)
            if drawerGestureState?.isPulling == true { drawerGestureState?.settle(open: false) }
        }
    }

    private func returnHome(velocity: CGFloat) {
        if reduceMotion {
            swipe.rest(on: store.activeSpaceID)
        } else {
            swipe.cancel(velocity: velocity)
        }
    }

    private func neighborSpaceID(for progress: CGFloat) -> UUID? {
        let activeSpaces = store.activeSpaces
        guard progress != 0,
              let index = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) else { return nil }
        let neighbor = progress < 0 ? index + 1 : index - 1
        return activeSpaces.indices.contains(neighbor) ? activeSpaces[neighbor].id : nil
    }

    internal func handleActiveSpaceChanged(to newID: UUID) {
        guard newID != lastObservedSpaceID else { return }
        let newIndex = store.activeSpaces.firstIndex(where: { $0.id == newID }) ?? 0
        let oldID = lastObservedSpaceID
        let oldIndex = lastObservedSpaceIndex
        lastObservedSpaceID = newID
        lastObservedSpaceIndex = newIndex
        guard swipe.activeID != newID else { return }

        guard !reduceMotion,
              let oldID,
              store.spaces.contains(where: { $0.id == oldID }),
              oldIndex != newIndex else {
            swipe.rest(on: newID)
            return
        }
        swipe.slide(to: newID, direction: newIndex > oldIndex ? 1 : -1)
    }

    // MARK: - Favorites Grid (Live Spring Reordering — Lifts Original Tile)

    /// Shows the bottom-bar space indicator dots/pill only when more than one active Space exists (#66).
    nonisolated public static func shouldShowSpaceIndicator(activeSpaceCount: Int) -> Bool {
        activeSpaceCount > 1
    }

    // MARK: - Bottom Bar (Left: History Drawer, Center: Centered Spaces, Right: New Space +)
}
