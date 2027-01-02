import SwiftUI
@preconcurrency import Translation

public struct MainWindowView: View {
    @Bindable public var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawerGestureState = LibraryDrawerGestureState()
    @State private var swipe = SidebarSwipeState()

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            // Isolated Space theme gradient backdrop so tab metadata ticks don't invalidate sibling subtrees
            SpaceThemeBackdropView(store: store)

            HStack(spacing: 0) {
                if store.isSidebarVisible {
                    SidebarDrawerSwapWrapper(store: store) {
                        SidebarView(store: store, drawerGestureState: drawerGestureState)
                            .onDisappear { store.video.refreshPanel() }
                            // 右の余白に重ね、リサイズ領域の6ptを片側だけに加算しない。
                            .overlay(alignment: .trailing) {
                                SidebarResizeHandleView(
                                    width: Binding(
                                        get: { store.sidebarWidth },
                                        set: { store.setSidebarWidth($0) }
                                    ),
                                    minWidth: 180,
                                    maxWidth: 380
                                )
                                .frame(width: 6)
                            }
                    }
                    .background(WindowSlideMark(part: .sidebar))
                }

                // Isolated Web canvas: zero SwiftUI .clipShape / .shadow offscreen passes
                WebCanvasSectionView(store: store)
                    .background(WindowSlideMark(part: .page) { [weak store] window in
                        guard let store, let window else { return }
                        let peek = SidebarPeekSlide()
                        store.sidebarToggleMotion = { [weak window] in SidebarToggleSlide.perform(in: window, $0) }
                        store.sidebarPeekMotion = { [weak window, weak store] showing, change in
                            peek.perform(showing: showing, width: (store?.sidebarWidth ?? 224) + 30, in: window, change)
                        }
                    })
                    .overlay(WindowSlideMark(part: .end))
            }
            .ignoresSafeArea(.container, edges: .top)

            // Left-edge hover floating sidebar shown in compact (collapsed) mode and fullscreen.
            if store.isCompactSidebarMode && store.isSidebarPeekVisible {
                FloatingSidebarOverlayView(store: store)
                    .background(WindowSlideMark(part: .peek))
                    .overlay(WindowSlideMark(part: .peekEnd))
                    .ignoresSafeArea(.container, edges: .top)
                    .zIndex(12)
            }

            // Isolated Library drawer overlay so opening/closing Cmd+Y does not re-evaluate MainWindowView (#145).
            LibraryDrawerOverlayView(store: store, gestureState: drawerGestureState)
                .zIndex(15)

            // Visual dimming for Command Bar — purely passive, never blocks clicks anywhere.
            if store.isCommandBarPresented && store.activeTabID != nil {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .zIndex(19)
            }

            if store.isCommandBarPresented {
                // Position Command Bar centered over the full window (including sidebar),
                // keeping its frame strictly bounded to the card itself so outside clicks
                // pass straight through to underlying views.
                VStack(spacing: 0) {
                    CommandBarView(store: store)
                        .padding(.horizontal, 24)
                        .padding(.top, 165)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .zIndex(20)
            }

            // Isolated toast observer so showing/hiding toasts never re-evaluates MainWindowView or WebViewContainer
            ToastOverlayView(store: store)
                .zIndex(30)

            // Isolated Bitwarden Save Password & WebAuthn Passkey overlays
            SavePasswordBannerOverlayView(store: store)
                .zIndex(35)

            PasskeyApprovalOverlayView(store: store)
                .zIndex(40)
        }
        .environment(swipe)
        .background(
            WindowChromeConfigurator(
                isWindowTranslucent: !store.isFullScreen && store.activeSpaceOutline.isSidebarBlurEnabled,
                sidebarWidth: store.sidebarWidth,
                isCompactSidebarMode: store.isCompactSidebarMode,
                isSidebarPeekVisible: store.isSidebarPeekVisible,
                // クロージャ経由で評価し、Cmd+Y / コマンドバー / サイト設定開閉で MainWindowView 全体を再評価しない (#157)
                isSidebarAutoHideSuspendedProvider: { [store] in
                    store.isSiteControlPresented
                        || store.isHistoryDrawerPresented
                        || store.isCommandBarPresented
                        || store.isSpaceEditorPresented
                        || store.inlineRenamingFolderID != nil
                        || store.inlineRenamingTabID != nil
                },
                shouldHideStandardWindowButtons: !store.isFullScreen
                    && !store.isSidebarVisible
                    && !store.isSidebarPeekVisible,
                onNavigateBack: { store.goBack() },
                onNavigateForward: { store.goForward() },
                onWindowOcclusionChanged: { isVisible in
                    store.handleMainWindowOcclusionChanged(isVisible: isVisible)
                },
                onFullScreenTransitionChanged: { inTransition in
                    store.handleFullScreenTransitionChanged(inProgress: inTransition)
                },
                onFullScreenChanged: { isFS in
                    store.isFullScreen = isFS
                    if !isFS {
                        store.isSidebarPeekVisible = false
                    }
                },
                onSidebarPeekChanged: { isPeekVisible in
                    store.showSidebarPeek(isPeekVisible)
                },
                onDiagnostic: { kind, detail in
                    store.logDiagnostic(kind, detail: detail)
                },
                onWindowVisibilityEvent: { store.syncHangWatchdogState() }
            )
        )
        .sheet(isPresented: $store.isSpaceEditorPresented) {
            SpaceEditorSheet(store: store)
        }
        .translationTask(store.translator.sessionConfiguration) { session in
            await store.translator.runPendingJob(using: session)
        }
        .frame(minWidth: 860, minHeight: 580)
        // Window lifetime drives the "no window, no page work" rule: when the last
        // main window closes, the store stops every loaded tab; when a window comes
        // back, the visible tab resumes. The root view exists exactly once per main
        // window, so appear/disappear is the window count.
        .onAppear {
            store.refreshSystemDarkMode()
            store.handleMainWindowAppeared()
        }
        .onChange(of: colorScheme) { _, _ in
            store.refreshSystemDarkMode()
        }
        .onDisappear {
            store.handleMainWindowDisappeared()
        }
    }
}
