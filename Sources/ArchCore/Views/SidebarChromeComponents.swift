import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Isolated Header Bar (Prevents Navigation/Loading State from Invalidating Tab List)

internal struct SidebarHeaderBarView: View {
    let store: BrowserStore
    let uiScale: CGFloat
    let secondaryText: Color

    private var activeRuntime: TabRuntimeState? {
        guard let tab = store.activeTab else { return nil }
        return store.runtimeState(for: tab.id)
    }

    var body: some View {
        HStack(spacing: 3) {
            if store.isFullScreen {
                FullScreenTrafficLightButtonsView()
                    .frame(width: 68, height: 22, alignment: .leading)
            } else {
                // Reserve space for native macOS traffic lights (68pt)
                Color.clear
                    .frame(width: 68, height: 22)
            }

            headerIconButton(
                systemName: "arrow.left",
                disabled: !(activeRuntime?.canGoBack ?? false),
                help: L10n.string("sidebar.help.back")
            ) {
                store.goBack()
            }

            headerIconButton(
                systemName: "arrow.right",
                disabled: !(activeRuntime?.canGoForward ?? false),
                help: L10n.string("sidebar.help.forward")
            ) {
                store.goForward()
            }

            headerIconButton(
                systemName: (activeRuntime?.isLoading ?? false) ? "xmark" : "arrow.clockwise",
                help: L10n.string("sidebar.help.reload")
            ) {
                store.reloadOrStop()
            }

            Spacer(minLength: 4)

            headerIconButton(
                systemName: "sidebar.left",
                help: store.isSidebarVisible ? L10n.string("sidebar.help.hideSidebar") : L10n.string("sidebar.help.showSidebar")
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    store.toggleSidebar()
                }
            }
        }
        .frame(height: 24)
        .background(WindowDragRegionView())
    }

    private func headerIconButton(
        systemName: String,
        disabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(store.appearanceSettings.uiSymbolFont(size: 11.5 * uiScale, role: .emphasis))
                .foregroundStyle(disabled ? secondaryText.opacity(0.32) : secondaryText)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

private struct FullScreenTrafficLightButtonsView: View {
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            trafficLight(
                color: Color(.sRGB, red: 1.0, green: 0.373, blue: 0.341, opacity: 1.0),
                stroke: Color.black.opacity(0.18),
                symbol: "xmark",
                symbolColor: Color.black.opacity(0.68),
                enabled: true,
                help: "閉じる"
            ) {
                NSApp.keyWindow?.performClose(nil)
            }

            // macOS disables miniaturize while in native fullscreen
            trafficLight(
                color: Color(.sRGB, red: 0.55, green: 0.55, blue: 0.58, opacity: 0.45),
                stroke: Color.black.opacity(0.12),
                symbol: "minus",
                symbolColor: Color.clear,
                enabled: false,
                help: "最小化（全画面中は無効）"
            ) {}

            trafficLight(
                color: Color(.sRGB, red: 0.157, green: 0.784, blue: 0.251, opacity: 1.0),
                stroke: Color.black.opacity(0.18),
                symbol: "arrow.down.right.and.arrow.up.left",
                symbolColor: Color.black.opacity(0.68),
                enabled: true,
                help: "全画面を終了"
            ) {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }
        }
        .padding(.leading, 4)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private func trafficLight(
        color: Color,
        stroke: Color,
        symbol: String,
        symbolColor: Color,
        enabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 12, height: 12)
                Circle()
                    .strokeBorder(stroke, lineWidth: 0.5)
                    .frame(width: 12, height: 12)
                if isHovering && enabled {
                    Image(systemName: symbol)
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(symbolColor)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

// MARK: - Isolated URL Pill (Prevents AdBlock Counter / Popover State from Invalidating Tab List)

internal struct SidebarURLBarView: View {
    @Bindable var store: BrowserStore
    let fontSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    @State private var isTranslateIconFlashing: Bool = false
    @State private var translateFlashTask: Task<Void, Never>?

    private var activeRuntime: TabRuntimeState? {
        guard let tab = store.activeTab else { return nil }
        return store.runtimeState(for: tab.id)
    }

    private var shouldShowKeyIcon: Bool {
        store.bitwardenSettings.isEnabled && (activeRuntime?.hasLoginInput ?? false)
    }

    var body: some View {
        let isDarkActive = store.isDarkModeActiveForCurrentSite
        let translationStatus = store.activeTabTranslationStatus
        let isTranslated: Bool = {
            if case .translated = translationStatus { return true }
            return false
        }()
        let isTranslating: Bool = {
            switch translationStatus {
            case .extracting, .translating: return true
            default: return false
            }
        }()
        let showKey = shouldShowKeyIcon || (store.isSiteControlPresented && store.siteControlActiveTab == .passwords)
        let showTranslate = store.shouldShowURLBarTranslateIcon || store.isTranslationPopoverPresented
        let showZoom = store.shouldShowURLBarZoomIndicator || store.isZoomPopoverPresented

        HStack(spacing: 3) {
            Text(store.activeHost ?? (store.activeURLString.isEmpty ? L10n.string("sidebar.urlPlaceholder") : store.activeURLString))
                .font(store.appearanceSettings.uiFont(size: max(11, fontSize - 0.5), role: .body))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(store.activeURLString.isEmpty ? palette.secondaryText : palette.primaryText.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    store.presentCommandBar(mode: .editCurrentURL)
                }

            // Zoom percentage pill shown whenever active tab zoom != 100% (#84)
            if showZoom {
                Button {
                    if NSEvent.modifierFlags.contains(.option) {
                        store.resetZoomTo100Percent()
                        store.isZoomPopoverPresented = false
                    } else {
                        store.isZoomPopoverPresented.toggle()
                    }
                } label: {
                    Text("\(store.activePageZoomPercentage)%")
                        .font(.system(size: max(9.5, fontSize - 3.5), weight: .semibold).monospacedDigit())
                        .foregroundStyle(store.isZoomPopoverPresented ? palette.primaryText : palette.secondaryText)
                        .padding(.horizontal, 5)
                        .frame(height: 18)
                        .background(
                            store.isZoomPopoverPresented ? palette.activeSurfaceFill : palette.primaryText.opacity(0.08),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("ズーム倍率 \(store.activePageZoomPercentage)%（クリックで調整・⌥クリックで100%にリセット）")
                .popover(isPresented: $store.isZoomPopoverPresented, arrowEdge: .bottom) {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Button {
                                store.zoomOutActiveTab()
                            } label: {
                                Image(systemName: "minus")
                                    .frame(width: 24, height: 22)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text("\(store.activePageZoomPercentage)%")
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .frame(minWidth: 46)

                            Button {
                                store.zoomInActiveTab()
                            } label: {
                                Image(systemName: "plus")
                                    .frame(width: 24, height: 22)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button("100% にリセット") {
                            store.resetZoomTo100Percent()
                            store.isZoomPopoverPresented = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                }
                .transition(.scale.combined(with: .opacity))
            }

            // Site Control (Sliders) + contextual Key icon (shown to the RIGHT of Sliders ONLY on login/password input pages)
            HStack(spacing: 2) {
                Button {
                    if store.isSiteControlPresented && store.siteControlActiveTab != .passwords {
                        store.isSiteControlPresented = false
                    } else {
                        store.siteControlActiveTab = .overview
                        store.isSiteControlPresented = true
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(store.appearanceSettings.uiSymbolFont(size: 11.5 * uiScale, role: .emphasis))
                            .foregroundStyle(
                                (store.isSiteControlPresented && store.siteControlActiveTab != .passwords) || isDarkActive
                                    ? palette.primaryText
                                    : palette.secondaryText
                            )
                            .frame(width: 22, height: 20)
                            .background(
                                (store.isSiteControlPresented && store.siteControlActiveTab != .passwords)
                                    ? palette.activeSurfaceFill
                                    : .clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .contentShape(Rectangle())

                        if isDarkActive {
                            Circle()
                                .fill(Color.yellow)
                                .frame(width: 5, height: 5)
                                .offset(x: -1, y: 1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(L10n.string("sidebar.help.siteControl"))

                if showKey {
                    Button {
                        if store.isSiteControlPresented && store.siteControlActiveTab == .passwords {
                            store.isSiteControlPresented = false
                        } else {
                            store.siteControlActiveTab = .passwords
                            store.isSiteControlPresented = true
                        }
                    } label: {
                        Image(systemName: store.isBitwardenUnlocked ? "key.fill" : "key")
                            .font(store.appearanceSettings.uiSymbolFont(size: 11 * uiScale, role: .emphasis))
                            .foregroundStyle(
                                (store.isSiteControlPresented && store.siteControlActiveTab == .passwords) || store.isBitwardenUnlocked
                                    ? palette.primaryText
                                    : palette.secondaryText
                            )
                            .frame(width: 22, height: 20)
                            .background(
                                (store.isSiteControlPresented && store.siteControlActiveTab == .passwords)
                                    ? palette.activeSurfaceFill
                                    : .clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("sidebar.help.bitwarden"))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .popover(isPresented: $store.isSiteControlPresented, arrowEdge: .trailing) {
                SiteControlPopoverView(store: store)
            }

            // Contextual Translate icon (shown to the RIGHT of Settings/Key ONLY on translatable foreign-language pages)
            if showTranslate {
                Button {
                    store.isTranslationPopoverPresented.toggle()
                } label: {
                    Group {
                        if isTranslating {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "translate")
                                .font(store.appearanceSettings.uiSymbolFont(size: 11 * uiScale, role: .emphasis))
                                .foregroundStyle(
                                    (isTranslated || isTranslateIconFlashing)
                                        ? Color.accentColor
                                        : (store.isTranslationPopoverPresented ? palette.primaryText : palette.secondaryText)
                                )
                                .scaleEffect(isTranslateIconFlashing ? 1.18 : 1.0)
                        }
                    }
                    .frame(width: 22, height: 20)
                    .background(
                        isTranslateIconFlashing
                            ? Color.accentColor.opacity(0.28)
                            : ((store.isTranslationPopoverPresented || isTranslated) ? palette.activeSurfaceFill : .clear),
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(
                                isTranslateIconFlashing ? Color.accentColor.opacity(0.85) : .clear,
                                lineWidth: 1.0
                            )
                    )
                    .shadow(
                        color: isTranslateIconFlashing ? Color.accentColor.opacity(0.65) : .clear,
                        radius: isTranslateIconFlashing ? 6 : 0
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .buttonStyle(.plain)
                .help(isTranslated ? L10n.string("sidebar.help.translated") : L10n.string("sidebar.help.translate"))
                .popover(isPresented: $store.isTranslationPopoverPresented, arrowEdge: .bottom) {
                    TranslationPopoverView(store: store)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6.5 * uiScale)
        .background(palette.surfaceFill, in: RoundedRectangle(cornerRadius: 8))
        .animation(.easeInOut(duration: 0.16), value: showTranslate)
        .animation(.easeInOut(duration: 0.16), value: showKey)
        .onChange(of: store.translationIconFlashToken) { _, _ in
            runSingleTranslateIconFlash()
        }
        .onDisappear {
            translateFlashTask?.cancel()
            translateFlashTask = nil
        }
    }

    private func runSingleTranslateIconFlash() {
        translateFlashTask?.cancel()
        withAnimation(.easeOut(duration: 0.24)) {
            isTranslateIconFlashing = true
        }
        translateFlashTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.42)) {
                isTranslateIconFlashing = false
            }
        }
    }
}

// MARK: - Favorite Tile Card (Arc-style Favicon-Tinted Selected Border & Fill)

internal struct FavoriteTileCardView: View {
    let host: String?
    let iconURL: URL?
    let fallbackText: String
    let isSelected: Bool
    let tileHeight: CGFloat
    let iconSize: CGFloat
    let palette: SidebarThemePalette

    @State private var accentColor: Color?
    @State private var isHovered: Bool = false

    private var resolvedAccent: Color {
        if let accentColor {
            return accentColor
        }
        if let host, !host.isEmpty,
           let cached = FaviconCache.shared.accentColor(forHost: host, iconURL: iconURL, isDarkBackground: palette.isDarkTheme) {
            return cached
        }
        return palette.primaryText.opacity(palette.isDarkTheme ? 0.52 : 0.36)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        FaviconView(
            host: host,
            iconURL: iconURL,
            fallbackText: fallbackText,
            size: iconSize,
            isDarkBackground: palette.isDarkTheme
        )
        .frame(maxWidth: .infinity)
        .frame(height: tileHeight)
        .background {
            if isSelected {
                ZStack {
                    shape.fill(palette.activeSurfaceFill)
                    shape.fill(resolvedAccent.opacity(palette.isDarkTheme ? 0.22 : 0.14))
                    if isHovered {
                        shape.fill(Color.white.opacity(palette.isDarkTheme ? 0.10 : 0.22))
                    }
                }
            } else {
                ZStack {
                    shape.fill(palette.surfaceFill)
                    if isHovered {
                        shape.fill(Color.white.opacity(palette.isDarkTheme ? 0.12 : 0.28))
                    }
                }
            }
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(
                    resolvedAccent.opacity(palette.isDarkTheme ? 0.92 : 0.82),
                    lineWidth: 2.0
                )
            } else if isHovered {
                shape.strokeBorder(
                    Color.white.opacity(palette.isDarkTheme ? 0.22 : 0.45),
                    lineWidth: 1.0
                )
            }
        }
        .contentShape(shape)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onAppear {
            refreshAccentColor()
        }
        .onChange(of: host) { _, _ in
            refreshAccentColor()
        }
        .onChange(of: iconURL) { _, _ in
            refreshAccentColor()
        }
        .onReceive(NotificationCenter.default.publisher(for: .archFaviconDidUpdate)) { notification in
            if let updatedHost = notification.object as? String,
               let currentHost = host?.lowercased(),
               updatedHost == currentHost {
                refreshAccentColor()
            }
        }
    }

    private func refreshAccentColor() {
        guard let host, !host.isEmpty else {
            accentColor = nil
            return
        }
        accentColor = FaviconCache.shared.accentColor(forHost: host, iconURL: iconURL, isDarkBackground: palette.isDarkTheme)
    }
}

// MARK: - Isolated Space Header Row (Local Hover State & Collapsible Pinned Toggle)

internal struct SidebarSpaceHeaderRowView: View {
    let store: BrowserStore
    let fontSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    @State private var isHovered: Bool = false

    private var isCollapsed: Bool {
        store.activeSpace.isPinnedSectionCollapsed
    }

    private var showChevron: Bool {
        isCollapsed || isHovered
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    store.toggleActiveSpacePinnedCollapsed()
                }
            } label: {
                HStack(spacing: 5) {
                    if showChevron {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(store.appearanceSettings.uiSymbolFont(size: max(9.5, fontSize - 4.0), role: .label))
                            .foregroundStyle(palette.secondaryText.opacity(isCollapsed ? 0.9 : 0.85))
                            .frame(width: 11, alignment: .center)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }

                    Text(store.activeSpace.name)
                        .font(store.appearanceSettings.uiFont(size: max(11, fontSize - 1.5), role: .label))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isCollapsed ? "Expand Stock Tabs" : "Collapse Stock Tabs")

            Menu {
                Button(L10n.string("menu.newFolder")) {
                    store.presentNewFolderSheet(parentFolderID: nil)
                }
                Button(L10n.string("context.editSpace")) {
                    store.editingSpaceID = store.activeSpaceID
                    store.isSpaceEditorPresented = true
                }
                Button(L10n.string("menu.newSpace")) {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                }
                if !store.activeSpace.todayTabs.isEmpty {
                    Divider()
                    Button(L10n.string("menu.clearFlowTabs")) {
                        store.clearTodayTabs()
                    }
                }
                if store.activeSpaces.count > 1 {
                    Divider()
                    Button {
                        store.archiveSpace(store.activeSpaceID)
                    } label: {
                        Label(L10n.string("context.archiveSpace"), systemImage: "archivebox")
                    }
                    Button(L10n.string("context.deleteSpace"), role: .destructive) {
                        store.deleteSpace(store.activeSpaceID)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(store.appearanceSettings.uiSymbolFont(size: 11.5 * uiScale, role: .label))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovered ? 0.88 : 0.0)
            .help("Space Options")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? palette.surfaceFill : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeInOut(duration: 0.14), value: isHovered)
        .animation(.easeInOut(duration: 0.16), value: isCollapsed)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
