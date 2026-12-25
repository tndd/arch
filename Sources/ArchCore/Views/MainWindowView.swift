import SwiftUI
@preconcurrency import Translation

public struct MainWindowView: View {
    @Bindable public var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            // Isolated Space theme gradient backdrop so tab metadata ticks don't invalidate sibling subtrees
            SpaceThemeBackdropView(store: store)

            HStack(spacing: 0) {
                if !store.isFullScreen && store.isSidebarVisible {
                    SidebarView(store: store)
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    // Native AppKit resize divider (mouseDownCanMoveWindow = false)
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

                // Isolated Web canvas: zero SwiftUI .clipShape / .shadow offscreen passes
                WebCanvasSectionView(store: store)
            }
            .ignoresSafeArea(.container, edges: .top)

            // Pinned sidebar toggle button: only shown outside fullscreen, staying at the exact
            // same top-left coordinates next to the traffic lights whether open or collapsed.
            if !store.isFullScreen {
                PinnedSidebarToggleButtonView(store: store)
                    .ignoresSafeArea(.container, edges: .top)
                    .zIndex(10)
            }

            // Fullscreen left-edge hover floating sidebar with integrated traffic light buttons.
            if store.isFullScreen && store.isFullScreenSidebarPeekVisible {
                FullScreenFloatingSidebarOverlayView(store: store)
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(12)
            }

            // Arc-style Library slide-out drawer (Spaces + Archived Spaces + History)
            if store.isHistoryDrawerPresented {
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                store.isHistoryDrawerPresented = false
                            }
                        }

                    LibraryDrawerView(store: store)
                        .ignoresSafeArea(.container, edges: .top)
                        .transition(.move(edge: .leading))
                }
                .zIndex(15)
            }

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
                isWindowTranslucent: !store.isFullScreen && store.isSidebarVisible && store.activeSpace.isSidebarBlurEnabled,
                sidebarWidth: store.sidebarWidth,
                isFullScreenSidebarPeekVisible: store.isFullScreenSidebarPeekVisible,
                onNavigateBack: { store.goBack() },
                onNavigateForward: { store.goForward() },
                onWindowOcclusionChanged: { isVisible in
                    store.handleMainWindowOcclusionChanged(isVisible: isVisible)
                },
                onFullScreenChanged: { isFS in
                    store.isFullScreen = isFS
                    if !isFS {
                        store.isFullScreenSidebarPeekVisible = false
                    }
                },
                onFullScreenSidebarPeekChanged: { isPeekVisible in
                    withAnimation(.easeOut(duration: 0.18)) {
                        store.isFullScreenSidebarPeekVisible = isPeekVisible
                    }
                }
            )
        )
        .sheet(isPresented: $store.isSpaceEditorPresented) {
            SpaceEditorSheet(store: store)
        }
        .translationTask(store.translationConfiguration) { session in
            await store.runPendingTranslation(using: session)
        }
        .frame(minWidth: 860, minHeight: 580)
        .animation(.easeInOut(duration: 0.18), value: store.isHistoryDrawerPresented)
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

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isBlurActive = !store.isFullScreen && store.isSidebarVisible && activeSpace.isSidebarBlurEnabled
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
            // Apply macOS behind-window vibrancy across the entire chrome frame
            // (sidebar + surrounding bezels/corners) so there is no seam at the sidebar edge;
            // the WebView canvas itself remains completely opaque on top.
            if isBlurActive {
                SidebarVibrancyBackdropView(material: activeSpace.sidebarBlurMaterial)
                themeGradient.opacity(themeOpacity)
            } else {
                themeGradient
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

private struct SidebarVibrancyBackdropView: NSViewRepresentable {
    let material: SidebarBlurMaterial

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
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = appKitMaterial
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != appKitMaterial {
            nsView.material = appKitMaterial
        }
        if nsView.blendingMode != .behindWindow {
            nsView.blendingMode = .behindWindow
        }
        if nsView.state != .active {
            nsView.state = .active
        }
        if nsView.isEmphasized {
            nsView.isEmphasized = false
        }
    }
}

private struct PinnedSidebarToggleButtonView: View {
    let store: BrowserStore

    var body: some View {
        let isDark = store.activeSpace.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        let uiScale = CGFloat(store.appearanceSettings.uiScale) * 1.2
        let isVisible = store.isSidebarVisible
        let palette = SidebarThemePalette(isDarkTheme: isDark)

        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                store.toggleSidebar()
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(store.appearanceSettings.uiSymbolFont(size: 11.5 * uiScale, role: .emphasis))
                .foregroundStyle(
                    isVisible
                        ? palette.secondaryText
                        : (isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
                )
                .frame(width: 22, height: 22)
                .background(
                    Group {
                        if !isVisible {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    isDark
                                        ? Color(.sRGB, red: 0.13, green: 0.13, blue: 0.16, opacity: 0.94)
                                        : Color(.sRGB, red: 0.95, green: 0.95, blue: 0.97, opacity: 0.96)
                                )
                        }
                    }
                )
                .overlay(
                    Group {
                        if !isVisible {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.14),
                                    lineWidth: 0.75
                                )
                        }
                    }
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isVisible ? "Hide Sidebar (⌘S)" : "Show Sidebar (⌘S)")
        // Matches SidebarView padding(.leading, 8) + traffic lights spacer (68) + HStack spacing (3)
        // and padding(.top, 6) + vertical centering of 22pt button in 24pt header bar (1).
        .padding(.leading, 79)
        .padding(.top, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct FullScreenFloatingSidebarOverlayView: View {
    let store: BrowserStore

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isDark = activeSpace.effectiveIsDark(isSystemDarkMode: isSystemDark)

        HStack(spacing: 0) {
            SidebarView(store: store)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                                    activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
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
                .shadow(color: .black.opacity(0.32), radius: 18, x: 4, y: 6)
                .padding(.leading, 8)
                .padding(.vertical, 8)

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

                if store.activeTab != nil || !store.warmingManagedTabs.isEmpty {
                    let displayed = store.displayedManagedTab
                    let warming = store.warmingManagedTabs
                    ZStack {
                        // Hardware CALayer cornerRadius on OpaqueWebHostNSView + .equatable() guard.
                        // Stays mounted even while `displayed == nil` so loading/prewarming WebViews
                        // attach to the NSWindow at full viewport size instead of stalling off-window.
                        WebViewContainer(
                            managedTab: displayed,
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
                    }
                } else {
                    EmptyCanvasView(store: store)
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
        .padding(.leading, (!store.isFullScreen && store.isSidebarVisible) ? 0 : bezel)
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

                Text("\(match.serviceName) uses DRM video protection. If playback fails in WKWebView, hand off to Safari or Chrome:")
                    .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Button("Open in Safari") {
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

private struct ToastOverlayView: View {
    let store: BrowserStore

    var body: some View {
        Group {
            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(store.appearanceSettings.uiFont(size: 12.5, role: .emphasis))
                        .foregroundStyle(.white.opacity(0.95))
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
                .allowsHitTesting(false)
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
