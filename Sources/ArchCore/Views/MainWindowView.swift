import SwiftUI
@preconcurrency import Translation

public struct MainWindowView: View {
    @Bindable public var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawerGestureState = LibraryDrawerGestureState()

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            // Isolated Space theme gradient backdrop so tab metadata ticks don't invalidate sibling subtrees
            SpaceThemeBackdropView(store: store)

            HStack(spacing: 0) {
                if store.isSidebarVisible {
                    SidebarDrawerSwapWrapper(store: store, gestureState: drawerGestureState) {
                        SidebarView(store: store, drawerGestureState: drawerGestureState)
                            .onDisappear { store.refreshVideoPanel() }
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
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }

                // Isolated Web canvas: zero SwiftUI .clipShape / .shadow offscreen passes
                WebCanvasSectionView(store: store)
            }
            .ignoresSafeArea(.container, edges: .top)

            // Left-edge hover floating sidebar shown in compact (collapsed) mode and fullscreen.
            if store.isCompactSidebarMode && store.isSidebarPeekVisible {
                FloatingSidebarOverlayView(store: store)
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(12)
            }

            // Isolated Library drawer overlay so opening/closing Cmd+Y does not re-evaluate MainWindowView (#145).
            LibraryDrawerOverlayView(store: store, gestureState: drawerGestureState)
                .zIndex(15)

            // Visual dimming for Command Bar — purely passive, never blocks clicks anywhere.
            if store.isCommandBarPresented && store.activeTab != nil {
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
        .background(
            WindowChromeConfigurator(
                isWindowTranslucent: !store.isFullScreen && store.activeSpace.isSidebarBlurEnabled,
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
                    withAnimation(.easeOut(duration: 0.18)) {
                        store.isSidebarPeekVisible = isPeekVisible
                    }
                },
                onDiagnostic: { kind, detail in
                    store.logDiagnostic(kind, detail: detail)
                }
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

private struct SpaceThemeBackdropView: View {
    let store: BrowserStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isBlurActive = !store.isFullScreen && activeSpace.isSidebarBlurEnabled
        let themeOpacity = max(0.0, min(1.0, activeSpace.sidebarThemeOpacity))
        let themeGradient = LinearGradient(
            colors: [
                activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        ZStack {
            // Keep NSVisualEffectView permanently mounted and toggle its active/hidden state
            // rather than destroying/recreating it across fullscreen transitions (#97).
            SidebarVibrancyBackdropView(
                material: activeSpace.sidebarBlurMaterial,
                isActive: isBlurActive
            )
            themeGradient
                .opacity(isBlurActive ? themeOpacity : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: store.activeSpaceID)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: activeSpace.themeColor)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            WindowDragRegionView()
                .frame(height: max(10, CGFloat(store.appearanceSettings.bezelThickness)))
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}

private struct SidebarVibrancyBackdropView: NSViewRepresentable {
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

private struct FloatingSidebarOverlayView: View {
    let store: BrowserStore

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isDark = activeSpace.effectiveIsDark(isSystemDarkMode: isSystemDark)
        let themeGradient = LinearGradient(
            colors: [
                activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let floatingOpacity = max(0.76, min(1.0, activeSpace.sidebarThemeOpacity))

        HStack(spacing: 0) {
            SidebarView(store: store, isFloatingOverlay: true)
                .background(
                    ZStack {
                        if activeSpace.isSidebarBlurEnabled {
                            SidebarVibrancyBackdropView(
                                material: activeSpace.sidebarBlurMaterial,
                                blendingMode: .withinWindow
                            )
                            themeGradient.opacity(floatingOpacity)
                        } else {
                            themeGradient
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

private struct WebCanvasSectionView: View {
    let store: BrowserStore

    var body: some View {
        let bezel = CGFloat(store.appearanceSettings.bezelThickness)
        let hasDRMBanner = store.activeDRMService != nil

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                DRMBannerContainerView(store: store)

                // Keep WebViewContainer permanently mounted so sleeping/closing the last tab
                // (including in native fullscreen, #93) never tears down and recreates the AppKit
                // OpaqueWebHostNSView hierarchy mid-transaction.
                let displayed = store.displayedManagedTab
                let warming = store.warmingManagedTabs
                ZStack {
                    WebViewContainer(
                        managedTab: displayed,
                        deferAttachment: store.isFullScreenTransitionInProgress,
                        warmingTabs: warming,
                        cornerRadius: hasDRMBanner ? 0 : 8,
                        maxRetainedHiddenWebViews: store.effectiveMaxRetainedHiddenWebViews
                    )
                    .equatable()

                    if displayed == nil {
                        // Opaque space-theme layer guarantees prewarming/loading WebViews behind
                        // the canvas never bleed through, even on the translucent empty canvas.
                        let isSystemDark = store.isSystemDarkMode
                        ZStack {
                            RoundedRectangle(cornerRadius: hasDRMBanner ? 0 : 8, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            store.activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                                            store.activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            if store.activeTab == nil {
                                EmptyCanvasView(store: store)
                            }
                        }
                    }

                    // Native error overlay when the active tab's main-frame load fails (#79).
                    PageLoadErrorOverlayView(store: store, cornerRadius: hasDRMBanner ? 0 : 8)
                }
            }

            // Isolated progress bar observer so estimatedProgress updates don't touch WebViewContainer
            TopProgressBarOverlayView(store: store)

            // Floating Find-in-Page bar (Cmd+F)
            if store.isFindBarPresented {
                HStack {
                    Spacer()
                    FindInPageBarView(store: store)
                        .padding(.top, 10)
                        .padding(.trailing, 14)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Subtle hairline border without .clipShape or .shadow offscreen render pass
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.black.opacity(0.24), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .padding(.top, bezel)
        .padding(.bottom, bezel)
        .padding(.trailing, bezel)
        .padding(.leading, store.isSidebarVisible ? 0 : bezel)
        .onAppear {
            store.ensureActiveTabLoaded()
        }
        .onChange(of: store.activeTab?.id) { _, _ in
            store.ensureActiveTabLoaded()
        }
        .onChange(of: store.activeSpaceID) { _, _ in
            store.ensureActiveTabLoaded()
        }
    }
}

private struct PageLoadErrorOverlayView: View {
    let store: BrowserStore
    let cornerRadius: CGFloat
    @State private var isShowingDetails: Bool = false

    private var activeRuntime: TabRuntimeState? {
        guard let tab = store.activeTab else { return nil }
        return store.runtimeState(for: tab.id)
    }

    var body: some View {
        if let runtime = activeRuntime, let loadError = runtime.loadError {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))

                VStack(spacing: 16) {
                    Image(systemName: loadError.iconName)
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 6) {
                        Text(loadError.title)
                            .font(store.appearanceSettings.uiFont(size: 18, role: .emphasis))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)

                        Text(loadError.message)
                            .font(store.appearanceSettings.uiFont(size: 13, role: .body))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 440)

                        if let urlString = loadError.url?.absoluteString, !urlString.isEmpty {
                            Text(urlString)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .frame(maxWidth: 460)
                                .padding(.top, 2)
                        }
                    }

                    HStack(spacing: 10) {
                        if runtime.canGoBack {
                            Button("戻る") {
                                store.goBack()
                            }
                            .buttonStyle(.bordered)
                        }

                        Button("再読み込み") {
                            store.reloadOrStop()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }

                    DisclosureGroup("詳細情報", isExpanded: $isShowingDetails) {
                        Text(loadError.technicalDetail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.top, 4)
                    }
                    .font(store.appearanceSettings.uiFont(size: 12, role: .body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
                }
                .padding(32)
            }
            .onChange(of: loadError) { _, _ in
                isShowingDetails = false
            }
        }
    }
}

private struct TopProgressBarOverlayView: View {
    let store: BrowserStore

    private var activeRuntime: TabRuntimeState? {
        guard let tab = store.activeTab else { return nil }
        return store.runtimeState(for: tab.id)
    }

    var body: some View {
        if let runtime = activeRuntime, runtime.isLoading {
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * max(0.08, runtime.estimatedProgress), height: 2)
                    .animation(.easeOut(duration: 0.15), value: runtime.estimatedProgress)
            }
            .frame(height: 2)
            .allowsHitTesting(false)
        }
    }
}

private struct DRMBannerContainerView: View {
    let store: BrowserStore

    var body: some View {
        if let match = store.activeDRMService {
            HStack(spacing: 10) {
                Image(systemName: "play.tv")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)

                Text(L10n.format("drm.bannerMessage", match.serviceName))
                    .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Button(L10n.string("context.openInSafari")) {
                    store.openCurrentInSafari()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                if let chromeName = MediaCompatibility.installedChromeName() {
                    Button("Open in \(chromeName)") {
                        store.openCurrentInChromium()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    store.dismissDRMBannerForCurrentSite()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("Dismiss for \(match.domain)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.sRGB, red: 0.14, green: 0.14, blue: 0.17, opacity: 1.0))
        }
    }
}

private struct EmptyCanvasView: View {
    let store: BrowserStore

    var body: some View {
        let isDark = store.activeSpace.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.24))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.08), lineWidth: 0.75)
            )
    }
}

/// ライブラリドロワーとサイドバーの入れ違いアニメーションで共有するイージング。
internal enum LibraryDrawerAnimation {
    static let historyDuration = 0.28
    /// 履歴は全幅を滑らせず、短い移動とフェードで開閉する (#172)。
    static let historyTravel: CGFloat = 40
    // 最高速を端点から約27ms内側に置き、最初・最後の端数フレームに依存させない。
    private static let first = (x: 0.24, y: 0.72)
    private static let second = (x: 0.17, y: 1.0)
    static let historySlide = Animation.timingCurve(first.x, first.y, second.x, second.y, duration: historyDuration)
    static let historyClose = Animation.timingCurve(
        1 - second.x, 1 - second.y, 1 - first.x, 1 - first.y, duration: historyDuration
    )
    static let curve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.20)

    static func transition(for section: LibrarySection, opening: Bool) -> Animation {
        guard section == .history else { return curve }
        return opening ? historySlide : historyClose
    }
}

/// サイドバー右スワイプ引き出し・履歴ドロワー左スワイプ閉じのリアルタイム進捗を
/// `MainWindowView` 本体を再評価せずに共有するための軽量観測状態。
@Observable
@MainActor
public final class LibraryDrawerGestureState {
    /// 左端スペースから右スワイプで履歴を引き出している進捗（`0.0`〜`1.0`）。
    public var interactivePullProgress: CGFloat = 0
    /// 履歴ドロワー上で左スワイプして閉じている進捗（`0.0`〜`1.0`）。
    public var interactiveDismissProgress: CGFloat = 0

    public init() {}

    public var isInteractivePulling: Bool {
        interactivePullProgress > 0.001
    }

    public var isInteractiveDismissing: Bool {
        interactiveDismissProgress > 0.001
    }

    public var isInteracting: Bool {
        isInteractivePulling || isInteractiveDismissing
    }

    /// ドロワーの表示進捗（`0.0` = 完全閉、`1.0` = 完全開）。
    public func effectiveProgress(isPresented: Bool) -> CGFloat {
        if isPresented {
            return max(0, min(1, 1 - interactiveDismissProgress))
        }
        return max(0, min(1, interactivePullProgress))
    }
}

/// 履歴ドロワー開閉時にレイアウト幅（および WKWebView サイズ）を一切変えず、
/// 履歴ドロワーが重なる間、下のサイドバーの操作を止める観測分離ラッパー。
/// サイドバーは動かさない。パネルと別々に動かすと、途中で止まって見えるため (#172)。
private struct SidebarDrawerSwapWrapper<Content: View>: View {
    let store: BrowserStore
    let gestureState: LibraryDrawerGestureState
    @ViewBuilder let content: () -> Content

    var body: some View {
        let progress = gestureState.effectiveProgress(isPresented: store.isHistoryDrawerPresented)
        content()
            .allowsHitTesting(progress < 0.01)
    }
}

internal extension View {
    @ViewBuilder
    func clippedIf(_ condition: Bool) -> some View {
        if condition {
            self.clipped()
        } else {
            self
        }
    }
}

/// ドロワーの移動とフェード。準備中の見えないパネルは、サイドバーの操作を奪わないよう画面外に置く。
/// 退避位置は補間しないため、表示の瞬間は移動距離の始点から動き出す。
private struct DrawerMotion: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let travel: CGFloat
    let fades: Bool
    let parked: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .offset(x: parked ? -760 : -travel * (1 - progress))
            .animation(nil, value: parked)
            .opacity(fades ? Double(progress) : 1)
    }
}

private struct LibraryDrawerOverlayView: View {
    @State private var retainHistoryPanel = false
    @State private var preparationDelayElapsed = false
    @State private var historyPanelMounted = false
    let store: BrowserStore
    let gestureState: LibraryDrawerGestureState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var drawerWidth: CGFloat {
        switch store.activeLibrarySection {
        case .downloads: return 460
        case .spaces, .history, .activity: return 760
        }
    }

    var body: some View {
        let isPresented = store.isHistoryDrawerPresented
        let isVisible = isPresented || gestureState.isInteractivePulling
        let progress = gestureState.effectiveProgress(isPresented: isPresented)
        let isInteracting = gestureState.isInteracting
        let showingHistory = isVisible && store.activeLibrarySection == .history
        let closingHistory = !isVisible && retainHistoryPanel
        let source = isVisible ? nil : store.history.preparationSource
        let prepared = historyPanelMounted && source != nil && store.history.timelineCaches[.history]?.key == source

        let fades = prepared || store.activeLibrarySection == .history
        let travel = fades ? LibraryDrawerAnimation.historyTravel : drawerWidth

        ZStack(alignment: .leading) {
            if isVisible {
                Color.black.opacity(0.24 * Double(progress))
                    .ignoresSafeArea()
                    .allowsHitTesting(isPresented && !gestureState.isInteractiveDismissing)
                    .onTapGesture {
                        store.isHistoryDrawerPresented = false
                    }
                    .transition(.opacity)
            }

            if isVisible || closingHistory || prepared {
                LibraryDrawerView(store: store, drawerGestureState: gestureState, preparingHistory: prepared)
                    .ignoresSafeArea(.container, edges: .top)
                    .environment(\.faviconCacheOnly, prepared)
                    .modifier(DrawerMotion(progress: progress, travel: travel, fades: fades, parked: prepared))
                    .id(fades)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .transition(fades ? .offset(x: -travel).combined(with: .opacity) : .move(edge: .leading))
            }
        }
        .animation(
            reduceMotion || isInteracting ? nil : LibraryDrawerAnimation.transition(for: store.activeLibrarySection, opening: isVisible),
            value: isVisible
        )
        // 閉じるときも同じパネルを終端まで動かして消す。
        // 退場トランジションに任せず、終端を描いてから検索・選択状態ごと破棄する。
        .task(id: showingHistory) {
            if showingHistory {
                retainHistoryPanel = true
            } else if retainHistoryPanel {
                if !reduceMotion {
                    do { try await Task.sleep(for: .seconds(LibraryDrawerAnimation.historyDuration) + .milliseconds(60)) }
                    catch { return }
                }
                retainHistoryPanel = false
            }
        }
        // 待機は準備可否だけで管理する。タイトル差分で履歴の版が進んでも延長しない。
        .task(id: source != nil) {
            historyPanelMounted = false
            preparationDelayElapsed = false
            guard source != nil else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            preparationDelayElapsed = true
        }
        .task(id: preparationDelayElapsed && !prepared ? source : nil) {
            guard preparationDelayElapsed, !prepared, let source else { return }
            // キャッシュ自体は監視対象外なので、初回解析が終わった時点で表示側に通知する。
            historyPanelMounted = false
            await store.history.prepareIfNeeded()
            guard !Task.isCancelled, store.history.preparationSource == source,
                  store.history.timelineCaches[.history]?.key == source else { return }
            historyPanelMounted = true
        }
    }
}

private struct ToastOverlayView: View {
    let store: BrowserStore

    var body: some View {
        Group {
            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Text(toast)
                            .font(store.appearanceSettings.uiFont(size: 12.5, role: .emphasis))
                            .foregroundStyle(.white.opacity(0.95))

                        if let actionTitle = store.toastActionTitle {
                            Button(actionTitle) {
                                store.performToastAction()
                            }
                            .buttonStyle(.plain)
                            .font(store.appearanceSettings.uiFont(size: 12, role: .emphasis))
                            .foregroundStyle(Color(red: 0.56, green: 0.76, blue: 1.0))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Color(.sRGB, red: 0.11, green: 0.11, blue: 0.14, opacity: 0.96),
                        in: Capsule()
                    )
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                    .padding(.bottom, 22)
                }
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(store.toastActionTitle != nil)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: store.toastMessage)
    }
}

private struct FindInPageBarView: View {
    @Bindable var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    private var hasNoMatches: Bool {
        store.findHasExecuted && !store.findBarQuery.isEmpty && store.findTotalMatches == 0
    }

    private var matchBadgeText: String {
        guard !store.findBarQuery.isEmpty else { return "" }
        if !store.findHasExecuted { return "" }
        if store.findTotalMatches == 0 { return "0 / 0" }
        return "\(store.findMatchIndex) / \(store.findTotalMatches)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                "ページ内を検索",
                text: Binding(
                    get: { store.findBarQuery },
                    set: { store.updateFindQuery($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(store.appearanceSettings.uiFont(size: 13, role: .body))
            .frame(width: 190)
            .focused($isFocused)
            .onSubmit {
                if NSEvent.modifierFlags.contains(.shift) {
                    store.findPreviousInPage()
                } else {
                    store.findNextInPage()
                }
            }

            if !matchBadgeText.isEmpty {
                Text(matchBadgeText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(hasNoMatches ? Color.red : Color.secondary)
                    .padding(.horizontal, 4)
            }

            Divider()
                .frame(height: 14)

            Button {
                store.findPreviousInPage()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.findBarQuery.isEmpty)
            .help("前を検索 (⌘⇧G)")

            Button {
                store.findNextInPage()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.findBarQuery.isEmpty)
            .help("次を検索 (⌘G)")

            Button {
                store.dismissFindBar()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("閉じる (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    hasNoMatches
                        ? Color.red.opacity(0.55)
                        : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 12, y: 4)
        .foregroundStyle(.primary)
        .onAppear {
            focusAndSelectAll()
        }
        .onChange(of: store.findBarFocusRequestID) { _, _ in
            focusAndSelectAll()
        }
        .onKeyPress(.escape) {
            store.dismissFindBar()
            return .handled
        }
    }

    private func focusAndSelectAll() {
        DispatchQueue.main.async {
            isFocused = true
            DispatchQueue.main.async {
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.selectAll(nil)
                }
            }
        }
    }
}
