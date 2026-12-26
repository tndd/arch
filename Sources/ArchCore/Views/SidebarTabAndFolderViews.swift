import AppKit
import SwiftUI

// MARK: - Reliable On-Demand Tab State-Change Pulse Overlay

/// タブの作成（バックグラウンド・通常）・画面遷移・状態変化時に確実に発火する
/// オンデマンド `TimelineView` ベースのハイライトパルス＋シマースイープ。
/// 待機中は `EmptyView` のみを返すためアイドル時の描画コストはゼロ。
internal struct TabPulseOverlayView: View {
    let pulseToken: Int
    let isPulseActiveOnAppear: Bool
    let cornerRadius: CGFloat
    let isDarkTheme: Bool

    @State private var pulseStartDate: Date?
    @State private var lastAnimatedToken: Int = 0
    @State private var clearTask: Task<Void, Never>?

    private static let totalDuration: TimeInterval = 0.92

    var body: some View {
        Group {
            if let startDate = pulseStartDate {
                TimelineView(.animation) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startDate))
                    let progress = min(1.0, elapsed / Self.totalDuration)
                    pulseLayer(progress: progress)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if isPulseActiveOnAppear, pulseToken > 0, lastAnimatedToken != pulseToken {
                startPulse(token: pulseToken)
            } else {
                lastAnimatedToken = pulseToken
            }
        }
        .onChange(of: pulseToken) { _, nextToken in
            guard nextToken > 0, nextToken != lastAnimatedToken else { return }
            startPulse(token: nextToken)
        }
        .onDisappear {
            clearTask?.cancel()
            clearTask = nil
            pulseStartDate = nil
        }
    }

    private func startPulse(token: Int) {
        lastAnimatedToken = token
        clearTask?.cancel()
        pulseStartDate = Date()
        let clearDelayMs = Int(Self.totalDuration * 1000) + 45
        clearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(clearDelayMs))
            guard !Task.isCancelled else { return }
            pulseStartDate = nil
            clearTask = nil
        }
    }

    @ViewBuilder
    private func pulseLayer(progress: Double) -> some View {
        // 0.00 -> 0.14: 立ち上がり / 0.14 -> 0.36: 発光キープ / 0.36 -> 1.00: 滑らかに減衰
        let intensity: Double = {
            if progress < 0.14 {
                let u = progress / 0.14
                return 1.0 - pow(1.0 - u, 2.5)
            } else if progress < 0.36 {
                let u = (progress - 0.14) / 0.22
                return 1.0 - 0.12 * u
            } else {
                let u = min(1.0, (progress - 0.36) / 0.64)
                return 0.88 * pow(1.0 - u, 2.2)
            }
        }()

        // 前半 68% で左端から右端へ光帯をスイープ
        let sweepU = min(1.0, progress / 0.68)
        let easedSweep = sweepU < 0.5
            ? 2 * sweepU * sweepU
            : 1 - pow(-2 * sweepU + 2, 2) / 2
        let shimmerPos = -0.35 + easedSweep * 1.70
        let shimmerAlpha = intensity * sin(sweepU * .pi)

        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            // テキストの可読性を保ちながら視認しやすい発光ウォッシュ
            shape.fill(
                isDarkTheme
                    ? Color.white.opacity(0.18 * intensity)
                    : Color.white.opacity(0.28 * intensity)
            )
            shape.fill(
                Color.accentColor.opacity((isDarkTheme ? 0.30 : 0.22) * intensity)
            )
            // 左→右へ流れるハイライトスイープ
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let bandWidth = max(42, width * 0.48)
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity((isDarkTheme ? 0.56 : 0.88) * shimmerAlpha),
                        .clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: bandWidth)
                .offset(x: shimmerPos * width - bandWidth * 0.5)
            }
            .clipShape(shape)

            // 輪郭のアクセントリム＋内側ハイライト
            shape.strokeBorder(
                Color.accentColor.opacity((isDarkTheme ? 0.92 : 0.84) * intensity),
                lineWidth: 1.5
            )
            shape.strokeBorder(
                Color.white.opacity((isDarkTheme ? 0.52 : 0.82) * intensity),
                lineWidth: 0.75
            )
        }
        .shadow(
            color: Color.accentColor.opacity((isDarkTheme ? 0.55 : 0.36) * intensity),
            radius: 6 * intensity
        )
    }
}

// MARK: - Isolated Tab Row View (Local Hover State — Hovering 1 Row Never Diffs Siblings)

internal struct SidebarTabRowView: View {
    let store: BrowserStore
    @Bindable var dragSession: SidebarDragSession
    let tab: BrowserTab
    let section: DropSectionKind
    let indentLevel: Int
    let fontSize: CGFloat
    let rowIconSize: CGFloat
    let uiScale: CGFloat
    let sidebarWidth: CGFloat
    let palette: SidebarThemePalette
    let tabFlightNamespace: Namespace.ID

    @State private var isHovered: Bool = false
    @State private var draftFolderName: String = ""

    private var isSelected: Bool {
        store.activeTab?.id == tab.id
    }

    private var isMultiSelected: Bool {
        store.isTabMultiSelected(tab.id)
    }

    private var isLifted: Bool {
        dragSession.isDraggingTab(tab.id)
    }

    private var isInlineRenaming: Bool {
        store.inlineRenamingTabID == tab.id
    }

    private var tabPulseToken: Int {
        store.tabPulseToken(for: tab.id)
    }

    private var isTabPulseActive: Bool {
        store.isTabPulseActive(tab.id)
    }

    private var runtime: TabRuntimeState? {
        store.runtimeState(for: tab.id)
    }

    private var isLoaded: Bool {
        store.isTabLoaded(tab.id)
    }

    var body: some View {
        tabRowBody(indent: indentLevel, selected: isSelected, multiSelected: isMultiSelected, hovered: isHovered)
            .opacity(isLifted ? 0.16 : 1.0)
            .overlay {
                if isLifted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.surfaceFill.opacity(0.35))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .foregroundStyle(palette.primaryText.opacity(0.28))
                        )
                        .padding(.leading, CGFloat(indentLevel * 14))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onHover { hovering in
                isHovered = hovering
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                if height > 18 {
                    dragSession.rowHeight = height
                }
            }
            .themedContextMenu(
                theme: { ThemedContextMenuTheme.from(store: store) },
                entries: { SidebarTabContextMenuBuilder.entries(store: store, tab: tab, palette: palette) }
            )
    }

    private func tabRowBody(indent: Int, selected: Bool, multiSelected: Bool, hovered: Bool) -> some View {
        let rt = runtime
        let loaded = isLoaded
        let currentURLString = rt?.url?.absoluteString ?? tab.urlString
        let isAwayFromPinned = tab.showsStockResetMinusButton(currentURLString: currentURLString)
        let titleParts = tab.sidebarTitleDisplay(liveTitle: rt?.title, currentURLString: currentURLString)
        let rowTitle = tab.sidebarRowTitle(liveTitle: rt?.title, currentURLString: currentURLString)

        let iconHost = URLResolver.host(for: tab.isPinned ? (tab.homeURL ?? tab.url) : (rt?.url ?? tab.url))
        let iconURL = tab.isPinned ? (tab.pinnedFaviconURL ?? tab.faviconURL) : tab.faviconURL
        let sessionProfile = store.sessionProfile(for: tab)

        let labelContent = HStack(spacing: 8) {
            if rt?.isLoading == true {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: rowIconSize, height: rowIconSize)
            } else {
                ZStack(alignment: .bottomTrailing) {
                    FaviconView(
                        host: iconHost,
                        iconURL: iconURL,
                        fallbackText: rowTitle,
                        size: rowIconSize,
                        isDarkBackground: palette.isDarkTheme
                    )
                    .opacity((tab.isPinned && !loaded && !selected) ? 0.72 : 1.0)

                    if let sessionProfile {
                        Circle()
                            .fill(sessionProfile.color.color)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle()
                                    .strokeBorder(palette.isDarkTheme ? Color.black.opacity(0.65) : Color.white.opacity(0.9), lineWidth: 1)
                            )
                            .offset(x: 2, y: 2)
                            .help("セッション: \(sessionProfile.name)")
                    }
                }
            }

            if isInlineRenaming {
                InlineRenameTextField(
                    initialText: titleParts.origin,
                    fontSize: fontSize,
                    isDarkTheme: palette.isDarkTheme,
                    onCommit: { newTitle in
                        store.commitInlineTabRename(tabID: tab.id, newTitle: newTitle)
                    },
                    onCancel: {
                        store.cancelInlineTabRename(tabID: tab.id)
                    }
                )
                .frame(height: fontSize + 6)
            } else if let navigatedCurrent = titleParts.navigatedCurrent {
                let primaryColor: Color = (selected || multiSelected)
                    ? palette.primaryText
                    : palette.primaryText.opacity(0.88)
                (
                    Text(titleParts.origin)
                        .foregroundStyle(palette.secondaryText)
                    + Text("/")
                        .foregroundStyle(palette.secondaryText.opacity(0.72))
                    + Text(navigatedCurrent)
                        .foregroundStyle(primaryColor)
                )
                .font(store.appearanceSettings.uiFont(size: fontSize, role: (selected || multiSelected) ? .emphasis : .body))
                .lineLimit(1)
                .truncationMode(.tail)
            } else {
                Text(titleParts.origin)
                    .font(store.appearanceSettings.uiFont(size: fontSize, role: (selected || multiSelected) ? .emphasis : .body))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(
                        (selected || multiSelected)
                            ? palette.primaryText
                            : palette.primaryText.opacity((tab.isPinned && !loaded) ? 0.68 : 0.86)
                    )
            }

            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        let showsTrailingAction: Bool = tab.isPinned ? hovered : (hovered || selected)
        let isMuted = store.isTabMuted(tab.id)
        let isPlayingAudio = rt?.isPlayingAudio == true
        let showsAudioIndicator = isPlayingAudio || isMuted

        return ZStack(alignment: .trailing) {
            HStack(spacing: 4) {
                labelContent
                if showsAudioIndicator {
                    Color.clear
                        .frame(width: 20, height: 18)
                }
                if showsTrailingAction {
                    Color.clear
                        .frame(width: isAwayFromPinned ? 20 : 18, height: 18)
                }
            }
            .padding(.leading, CGFloat(8 + indent * 14))
            .padding(.trailing, 7)
            .padding(.vertical, 6 * uiScale)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(
                        multiSelected
                            ? palette.activeSurfaceFill.opacity(0.85)
                            : (selected
                                ? palette.activeSurfaceFill
                                : (hovered ? palette.surfaceFill.opacity(0.7) : .clear))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        multiSelected ? palette.primaryText.opacity(0.24) : .clear,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )
            .overlay {
                TabPulseOverlayView(
                    pulseToken: tabPulseToken,
                    isPulseActiveOnAppear: isTabPulseActive,
                    cornerRadius: 8,
                    isDarkTheme: palette.isDarkTheme
                )
            }
            .overlay {
                if !isInlineRenaming && !isLifted {
                    // Cover the ENTIRE padded row (left indent, top/bottom padding, and label)
                    // so clicking anywhere on the visible tab row activates or drags on the first click (#72).
                    SidebarItemInteractionOverlay(
                        dragSession: dragSession,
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
                                title: rowTitle,
                                host: iconHost,
                                iconURL: iconURL,
                                count: ids.count,
                                isDarkBackground: palette.isDarkTheme,
                                startedAsTile: false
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

            HStack(spacing: 4) {
                if showsAudioIndicator {
                    Button {
                        store.toggleMuteTab(tab.id)
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(store.appearanceSettings.uiSymbolFont(size: max(10, fontSize * 0.76), role: .emphasis))
                            .foregroundStyle(isMuted ? palette.secondaryText : palette.primaryText.opacity(0.9))
                            .frame(width: 20, height: 20)
                            .background(
                                isMuted ? palette.primaryText.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isMuted ? "ミュートを解除" : "タブをミュート")
                }

                if tab.isPinned {
                    if hovered {
                        if isAwayFromPinned {
                            Button {
                                store.closeOrSleepTab(tab.id)
                            } label: {
                                Image(systemName: "minus")
                                    .font(store.appearanceSettings.uiSymbolFont(size: max(11, fontSize * 0.82), role: .emphasis))
                                    .foregroundStyle(palette.secondaryText.opacity(0.9))
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("sidebar.help.returnToStock"))
                        } else {
                            Button {
                                store.deleteTab(tab.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(store.appearanceSettings.uiSymbolFont(size: max(9.5, fontSize * 0.72), role: .heavy))
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 18, height: 18)
                                    .background(palette.primaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("sidebar.help.removeTab"))
                        }
                    }
                } else if hovered || selected {
                    Button {
                        store.deleteTab(tab.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(store.appearanceSettings.uiSymbolFont(size: max(9.5, fontSize * 0.72), role: .heavy))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 18, height: 18)
                            .background(palette.primaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("sidebar.help.removeTab"))
                }
            }
            .padding(.trailing, 7)
        }
    }
}

internal enum SidebarTabContextMenuBuilder {
    @MainActor
    static func entries(
        store: BrowserStore,
        tab: BrowserTab,
        palette: SidebarThemePalette
    ) -> [ThemedContextMenuEntry] {
        let actionIDs = store.effectiveActionTabIDs(for: tab.id)
        let isBulk = actionIDs.count > 1
        let bulkCount = actionIDs.count

        if isBulk {
            let tabs = actionIDs.compactMap { store.tab(withID: $0) }
            let allPinned = tabs.allSatisfy(\.isPinned)
            let allFavorite = tabs.allSatisfy(\.isFavorite)

            var folderSubItems: [ThemedContextMenuEntry] = [
                .item("Top Level (Stock)", systemImage: "tray") {
                    store.moveTabsToPinned(actionIDs, folderID: nil, before: nil)
                }
            ]
            if !store.activeSpace.folders.isEmpty {
                folderSubItems.append(.divider)
                for folder in store.activeSpace.folders {
                    let dot = folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme)
                    folderSubItems.append(
                        .item(folder.name, swatchColor: dot) {
                            store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                        }
                    )
                }
            }
            folderSubItems.append(.divider)
            folderSubItems.append(
                .item("New Folder with Selection…", systemImage: "folder.badge.plus") {
                    let folder = store.createFolder(name: "", parentFolderID: nil)
                    store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                    store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
                }
            )

            return [
                .item(
                    allPinned ? "Remove \(bulkCount) Tabs from Stock" : "Add \(bulkCount) Tabs to Stock",
                    systemImage: allPinned ? "pin.slash" : "pin"
                ) {
                    store.togglePinTabs(actionIDs, pin: !allPinned)
                },
                .item(
                    allFavorite ? "Remove \(bulkCount) Tabs from Grid" : "Add \(bulkCount) Tabs to Grid",
                    systemImage: allFavorite ? "heart.slash" : "heart"
                ) {
                    store.toggleFavoriteTabs(actionIDs, favorite: !allFavorite)
                },
                .submenu("Move \(bulkCount) Tabs to Folder", systemImage: "folder", items: folderSubItems),
                .divider,
                .item("Close \(bulkCount) Tabs", systemImage: "xmark", isDestructive: true) {
                    store.deleteTabs(actionIDs)
                }
            ]
        }

        var entries: [ThemedContextMenuEntry] = []

        entries.append(
            .item(L10n.string("context.renameTab"), systemImage: "pencil") {
                store.presentRenameTab(tabID: tab.id)
            }
        )
        if tab.customTitle != nil {
            entries.append(
                .item(L10n.string("context.resetTabName"), systemImage: "arrow.uturn.backward") {
                    store.clearCustomTabTitle(id: tab.id)
                }
            )
        }

        entries.append(.divider)

        entries.append(
            .item(
                tab.isPinned ? L10n.string("context.removeFromStock") : L10n.string("context.addToStock"),
                systemImage: tab.isPinned ? "pin.slash" : "pin",
                shortcutHint: "⌘D"
            ) {
                store.togglePin(tabID: tab.id)
            }
        )
        entries.append(
            .item(
                tab.isFavorite ? L10n.string("context.removeFromGrid") : L10n.string("context.addToGrid"),
                systemImage: tab.isFavorite ? "heart.slash" : "heart"
            ) {
                store.toggleFavorite(tabID: tab.id)
            }
        )

        var folderItems: [ThemedContextMenuEntry] = []
        if tab.folderID != nil {
            folderItems.append(
                .item(L10n.string("context.topLevelStock"), systemImage: "tray") {
                    store.moveTab(tab.id, toFolderID: nil)
                }
            )
            folderItems.append(.divider)
        }
        for folder in store.activeSpace.folders {
            let dot = folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme)
            folderItems.append(
                .item(folder.name, swatchColor: dot, isChecked: tab.folderID == folder.id) {
                    store.moveTab(tab.id, toFolderID: folder.id)
                }
            )
        }
        if !store.activeSpace.folders.isEmpty {
            folderItems.append(.divider)
        }
        folderItems.append(
            .item(L10n.string("menu.newFolder"), systemImage: "folder.badge.plus") {
                let folder = store.createFolder(name: "", parentFolderID: nil)
                store.moveTab(tab.id, toFolderID: folder.id)
                store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
            }
        )
        entries.append(
            .submenu(L10n.string("context.moveToFolder"), systemImage: "folder", items: folderItems)
        )

        if tab.canResetToPinnedURL {
            entries.append(
                .item(L10n.string("context.resetToStockURL"), systemImage: "arrow.uturn.left") {
                    store.resetTabToPinnedURL(tabID: tab.id)
                }
            )
        }

        if store.isTabLoaded(tab.id) || store.isTabMuted(tab.id) {
            let isMuted = store.isTabMuted(tab.id)
            entries.append(
                .item(
                    isMuted ? "ミュートを解除" : "タブをミュート",
                    systemImage: isMuted ? "speaker.wave.2" : "speaker.slash"
                ) {
                    store.toggleMuteTab(tab.id)
                }
            )
        }

        var sessionItems: [ThemedContextMenuEntry] = [
            .item("スペース既定", isChecked: tab.sessionProfileID == nil) {
                store.setTabSessionProfile(tab.id, profileID: nil)
            }
        ]
        if !store.sessionProfiles.isEmpty {
            sessionItems.append(.divider)
            for profile in store.sessionProfiles {
                sessionItems.append(
                    .item(profile.name, swatchColor: profile.color.color, isChecked: tab.sessionProfileID == profile.id) {
                        store.setTabSessionProfile(tab.id, profileID: profile.id)
                    }
                )
            }
        }
        sessionItems.append(.divider)
        sessionItems.append(
            .item("新しい独立セッションを割り当て", systemImage: "person.badge.plus") {
                let profile = store.createSessionProfile()
                store.setTabSessionProfile(tab.id, profileID: profile.id)
            }
        )
        sessionItems.append(
            .item("新しい独立セッションで複製", systemImage: "plus.square.on.square") {
                _ = store.duplicateTabInNewSession(tab.id)
            }
        )
        entries.append(
            .submenu("セッション", systemImage: "person.2", items: sessionItems)
        )

        entries.append(.divider)

        entries.append(
            .item(L10n.string("context.copyURL"), systemImage: "link", shortcutHint: "⇧⌘C") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.urlString, forType: .string)
                store.showToast(L10n.string("toast.copiedURL"))
            }
        )
        entries.append(
            .item(L10n.string("context.openInSafari"), systemImage: "safari") {
                if let url = tab.url {
                    _ = MediaCompatibility.openInSafari(url)
                }
            }
        )

        entries.append(.divider)

        if tab.isPinned || tab.isFavorite {
            if store.isTabLoaded(tab.id) {
                entries.append(
                    .item(L10n.string("context.unloadTab"), systemImage: "moon.zzz") {
                        store.closeOrSleepTab(tab.id)
                    }
                )
            }
            entries.append(
                .item(L10n.string("context.deletePermanently"), systemImage: "trash", isDestructive: true) {
                    store.deleteTab(tab.id)
                }
            )
        } else {
            entries.append(
                .item(L10n.string("context.closeTab"), systemImage: "xmark", isDestructive: true) {
                    store.deleteTab(tab.id)
                }
            )
        }

        return entries
    }
}

internal struct SidebarTabContextMenuContent: View {
    let store: BrowserStore
    let tab: BrowserTab

    private var actionIDs: [UUID] {
        store.effectiveActionTabIDs(for: tab.id)
    }

    private var isBulk: Bool {
        actionIDs.count > 1
    }

    private var bulkCount: Int {
        actionIDs.count
    }

    var body: some View {
        if isBulk {
            let tabs = actionIDs.compactMap { store.tab(withID: $0) }
            let allPinned = tabs.allSatisfy(\.isPinned)
            let allFavorite = tabs.allSatisfy(\.isFavorite)

            Button(allPinned ? "Remove \(bulkCount) Tabs from Stock" : "Add \(bulkCount) Tabs to Stock") {
                store.togglePinTabs(actionIDs, pin: !allPinned)
            }
            Button(allFavorite ? "Remove \(bulkCount) Tabs from Grid" : "Add \(bulkCount) Tabs to Grid") {
                store.toggleFavoriteTabs(actionIDs, favorite: !allFavorite)
            }

            Menu("Move \(bulkCount) Tabs to Folder") {
                Button("Top Level (Stock)") {
                    store.moveTabsToPinned(actionIDs, folderID: nil, before: nil)
                }
                if !store.activeSpace.folders.isEmpty {
                    Divider()
                }
                ForEach(store.activeSpace.folders) { folder in
                    Button(folder.name) {
                        store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                    }
                }
                Divider()
                Button("New Folder with Selection…") {
                    let folder = store.createFolder(name: "", parentFolderID: nil)
                    store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                    store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
                }
            }

            Divider()

            Button("Close \(bulkCount) Tabs", role: .destructive) {
                store.deleteTabs(actionIDs)
            }
        } else {
            Button(L10n.string("context.renameTab")) {
                store.presentRenameTab(tabID: tab.id)
            }
            if tab.customTitle != nil {
                Button(L10n.string("context.resetTabName")) {
                    store.clearCustomTabTitle(id: tab.id)
                }
            }

            Divider()

            Button(tab.isPinned ? L10n.string("context.removeFromStock") : L10n.string("context.addToStock")) {
                store.togglePin(tabID: tab.id)
            }
            Button(tab.isFavorite ? L10n.string("context.removeFromGrid") : L10n.string("context.addToGrid")) {
                store.toggleFavorite(tabID: tab.id)
            }

            Menu(L10n.string("context.moveToFolder")) {
                if tab.folderID != nil {
                    Button(L10n.string("context.topLevelStock")) {
                        store.moveTab(tab.id, toFolderID: nil)
                    }
                    Divider()
                }
                ForEach(store.activeSpace.folders) { folder in
                    Button(folder.name) {
                        store.moveTab(tab.id, toFolderID: folder.id)
                    }
                }
                if !store.activeSpace.folders.isEmpty {
                    Divider()
                }
                Button(L10n.string("menu.newFolder")) {
                    let folder = store.createFolder(name: "", parentFolderID: nil)
                    store.moveTab(tab.id, toFolderID: folder.id)
                    store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
                }
            }

            if tab.canResetToPinnedURL {
                Button(L10n.string("context.resetToStockURL")) {
                    store.resetTabToPinnedURL(tabID: tab.id)
                }
            }

            if store.isTabLoaded(tab.id) || store.isTabMuted(tab.id) {
                Button(store.isTabMuted(tab.id) ? "ミュートを解除" : "タブをミュート") {
                    store.toggleMuteTab(tab.id)
                }
            }

            Menu("セッション") {
                Button {
                    store.setTabSessionProfile(tab.id, profileID: nil)
                } label: {
                    if tab.sessionProfileID == nil {
                        Label("スペース既定", systemImage: "checkmark")
                    } else {
                        Text("スペース既定")
                    }
                }

                if !store.sessionProfiles.isEmpty {
                    Divider()
                    ForEach(store.sessionProfiles) { profile in
                        Button {
                            store.setTabSessionProfile(tab.id, profileID: profile.id)
                        } label: {
                            if tab.sessionProfileID == profile.id {
                                Label(profile.name, systemImage: "checkmark")
                            } else {
                                Text(profile.name)
                            }
                        }
                    }
                }

                Divider()
                Button("新しい独立セッションを割り当て") {
                    let profile = store.createSessionProfile()
                    store.setTabSessionProfile(tab.id, profileID: profile.id)
                }
                Button("新しい独立セッションで複製") {
                    _ = store.duplicateTabInNewSession(tab.id)
                }
            }

            Divider()

            Button(L10n.string("context.copyURL")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.urlString, forType: .string)
                store.showToast(L10n.string("toast.copiedURL"))
            }

            Button(L10n.string("context.openInSafari")) {
                if let url = tab.url {
                    _ = MediaCompatibility.openInSafari(url)
                }
            }

            Divider()

            if tab.isPinned || tab.isFavorite {
                if store.isTabLoaded(tab.id) {
                    Button(L10n.string("context.unloadTab")) {
                        store.closeOrSleepTab(tab.id)
                    }
                }
                Button(L10n.string("context.deletePermanently"), role: .destructive) {
                    store.deleteTab(tab.id)
                }
            } else {
                Button(L10n.string("context.closeTab"), role: .destructive) {
                    store.deleteTab(tab.id)
                }
            }
        }
    }
}

// MARK: - Isolated Recursive Folder Tree (Local Hover State, Zero AnyView)

internal struct FolderTreeView: View {
    @Bindable var store: BrowserStore
    @Bindable var dragSession: SidebarDragSession
    let folder: TabFolder
    let depth: Int
    let fontSize: CGFloat
    let iconSize: CGFloat
    let uiScale: CGFloat
    let sidebarWidth: CGFloat
    let palette: SidebarThemePalette
    let tabFlightNamespace: Namespace.ID

    @State private var isHovered: Bool = false
    @State private var draftFolderName: String = ""

    private var isDropTargeted: Bool {
        dragSession.hoverTargetFolderID == folder.id && dragSession.isDragging
    }

    private var isLifted: Bool {
        dragSession.draggingFolderID == folder.id
    }

    private var isInlineRenaming: Bool {
        store.inlineRenamingFolderID == folder.id
    }

    /// Persisted (or deterministically resolved) per-folder accent color (#88, #98).
    private var resolvedFolderColor: FolderAccentColor {
        folder.resolvedColor
    }

    private var folderAccentColor: Color {
        resolvedFolderColor.accentColor(isDarkTheme: palette.isDarkTheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            folderRowBody(indent: depth)
                .opacity(isLifted ? 0.30 : 1.0)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .onHover { hovering in
                    isHovered = hovering
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(SidebarDragSpace.name))
                } action: { frame in
                    dragSession.registerFolderRowFrame(frame, for: folder.id)
                }
                .themedContextMenu(
                    theme: { ThemedContextMenuTheme.from(store: store) },
                    entries: {
                        var items: [ThemedContextMenuEntry] = [
                            .item(L10n.string("context.newTabInFolder"), systemImage: "plus.rectangle.on.folder") {
                                store.presentCommandBar(mode: .newTabInFolder(folder.id))
                            },
                            .item(L10n.string("context.newSubfolder"), systemImage: "folder.badge.plus") {
                                store.beginNewFolderInline(parentFolderID: folder.id)
                            },
                            .item(L10n.string("context.renameFolder"), systemImage: "pencil") {
                                store.beginFolderRename(folderID: folder.id)
                            },
                            .submenu(
                                L10n.string("context.folderColor"),
                                systemImage: "paintpalette",
                                items: FolderAccentColor.paletteOrder.map { option in
                                    .item(
                                        option.localizedName,
                                        swatchColor: option.accentColor(isDarkTheme: palette.isDarkTheme),
                                        isChecked: option == resolvedFolderColor
                                    ) {
                                        store.setFolderColor(id: folder.id, color: option)
                                    }
                                }
                            )
                        ]
                        if folder.parentFolderID != nil {
                            items.append(
                                .item(L10n.string("context.moveFolderTopLevel"), systemImage: "arrow.up.left") {
                                    store.moveFolder(folder.id, intoParent: nil)
                                }
                            )
                        }
                        items.append(.divider)
                        items.append(
                            .item(L10n.string("context.deleteFolder"), systemImage: "trash", isDestructive: true) {
                                store.deleteFolder(id: folder.id)
                            }
                        )
                        return items
                    }
                )

            if folder.isExpanded && !isLifted {
                let childTabs = dragSession.projectedPinnedTabs(
                    base: store.activeSpace.tabs(inFolder: folder.id),
                    folderID: folder.id,
                    store: store
                )
                let childFolders = store.activeSpace.childFolders(of: folder.id)

                HStack(alignment: .top, spacing: 6) {
                    // Left vertical guide bar delineating the folder's child scope (#88, #98)
                    Capsule(style: .continuous)
                        .fill(folderAccentColor.opacity(palette.isDarkTheme ? 0.80 : 0.88))
                        .frame(width: 2.5)
                        .padding(.vertical, 3)

                    VStack(alignment: .leading, spacing: 4) {
                        if childTabs.isEmpty && childFolders.isEmpty {
                            Text(L10n.string("sidebar.emptyFolderHint"))
                                .font(store.appearanceSettings.uiFont(size: max(10, fontSize - 2.5), role: .body))
                                .foregroundStyle(palette.secondaryText.opacity(0.55))
                                .padding(.leading, 6)
                                .padding(.vertical, 3)
                                .onGeometryChange(for: CGRect.self) { proxy in
                                    proxy.frame(in: .named(SidebarDragSpace.name))
                                } action: { frame in
                                    dragSession.registerFolderTabsFrame(frame, for: folder.id)
                                }
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(childTabs) { tab in
                                    SidebarTabRowView(
                                        store: store,
                                        dragSession: dragSession,
                                        tab: tab,
                                        section: .pinned(folderID: folder.id),
                                        indentLevel: 0,
                                        fontSize: fontSize,
                                        rowIconSize: iconSize,
                                        uiScale: uiScale,
                                        sidebarWidth: sidebarWidth,
                                        palette: palette,
                                        tabFlightNamespace: tabFlightNamespace
                                    )
                                }
                            }
                            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(SidebarDragSpace.name))
                            } action: { frame in
                                dragSession.registerFolderTabsFrame(frame, for: folder.id)
                            }

                            ForEach(childFolders) { sub in
                                FolderTreeView(
                                    store: store,
                                    dragSession: dragSession,
                                    folder: sub,
                                    depth: 0,
                                    fontSize: fontSize,
                                    iconSize: iconSize,
                                    uiScale: uiScale,
                                    sidebarWidth: sidebarWidth,
                                    palette: palette,
                                    tabFlightNamespace: tabFlightNamespace
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, CGFloat(10 + depth * 12))
            }
        }
        .onDisappear {
            dragSession.unregisterFolderFrames(for: folder.id)
        }
        .onAppear {
            if isInlineRenaming {
                draftFolderName = store.inlineFolderPlaceholderName != nil ? "" : folder.name
            }
        }
        .onChange(of: isInlineRenaming) { _, renaming in
            if renaming {
                draftFolderName = store.inlineFolderPlaceholderName != nil ? "" : folder.name
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: isInlineRenaming)
    }

    private func folderRowBody(indent: Int) -> some View {
        let folderColor = resolvedFolderColor
        let accent = folderColor.accentColor(isDarkTheme: palette.isDarkTheme)
        let pillFill = isDropTargeted
            ? accent.opacity(palette.isDarkTheme ? 0.36 : 0.32)
            : accent.opacity(palette.isDarkTheme ? (isHovered ? 0.24 : 0.16) : (isHovered ? 0.25 : 0.19))
        let pillStroke = accent.opacity(palette.isDarkTheme ? (isDropTargeted ? 0.85 : 0.45) : (isDropTargeted ? 0.88 : 0.60))
        let labelColor = folderColor.labelColor(isDarkTheme: palette.isDarkTheme)
        let placeholderName = store.inlineFolderPlaceholderName
        let cornerRadius: CGFloat = isInlineRenaming ? 10 : 8
        let cardShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let cardFill = isInlineRenaming
            ? accent.opacity(palette.isDarkTheme ? 0.22 : 0.20)
            : pillFill
        let cardStroke = isInlineRenaming
            ? accent.opacity(palette.isDarkTheme ? 0.58 : 0.62)
            : pillStroke
        let headerTrailingPadding: CGFloat = isInlineRenaming ? 10 : 13
        let headerTopPadding: CGFloat = (isInlineRenaming ? 6 : 5) * uiScale
        let shadowColor = Color.black.opacity(isInlineRenaming ? (palette.isDarkTheme ? 0.22 : 0.08) : 0)
        let shadowRadius: CGFloat = isInlineRenaming ? 6 : 0
        let shadowY: CGFloat = isInlineRenaming ? 2 : 0

        return ZStack(alignment: .trailing) {
            HStack(spacing: 6) {
                // Single unified container (#102) so SwiftUI smoothly morphs the border,
                // width, and height as the folder pill expands/collapses into the edit card.
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        FolderDisclosureTriangle(isExpanded: folder.isExpanded)
                            .fill(labelColor.opacity(0.9))
                            .frame(width: 8, height: 8)

                        if isInlineRenaming {
                            InlineRenameTextField(
                                initialText: placeholderName != nil ? "" : folder.name,
                                placeholder: placeholderName,
                                fontSize: fontSize,
                                isDarkTheme: palette.isDarkTheme,
                                commitOnEndEditing: false,
                                onTextChange: { text in
                                    draftFolderName = text
                                },
                                onCommit: { newName in
                                    store.commitInlineFolderRename(folderID: folder.id, newName: newName)
                                },
                                onCancel: {
                                    store.cancelInlineFolderRename(folderID: folder.id)
                                }
                            )
                            .frame(maxWidth: .infinity, minHeight: fontSize + 4, maxHeight: fontSize + 6)
                        } else {
                            Text(folder.name)
                                .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(labelColor)
                        }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, headerTrailingPadding)
                    .padding(.top, headerTopPadding)
                    .padding(.bottom, 5 * uiScale)

                    if isInlineRenaming {
                        VStack(alignment: .leading, spacing: 0) {
                            Rectangle()
                                .fill(accent.opacity(palette.isDarkTheme ? 0.24 : 0.22))
                                .frame(height: 0.75)
                                .padding(.horizontal, 10)

                            FolderInlineColorPaletteRow(
                                selectedColor: folderColor,
                                isDarkTheme: palette.isDarkTheme,
                                dotSize: 16,
                                onSelectColor: { color in
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        store.setFolderColor(id: folder.id, color: color)
                                    }
                                }
                            )
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                            .padding(.bottom, 7)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .frame(maxWidth: isInlineRenaming ? .infinity : nil, alignment: .leading)
                .background {
                    ZStack {
                        cardShape.fill(cardFill)
                        if isInlineRenaming {
                            FolderInlineEditOutsideClickMonitor {
                                store.commitInlineFolderRename(folderID: folder.id, newName: draftFolderName)
                            }
                        }
                    }
                }
                .clipShape(cardShape)
                .overlay(
                    cardShape
                        .strokeBorder(cardStroke, lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)

                if !isInlineRenaming {
                    Spacer(minLength: 4)

                    if isHovered {
                        Color.clear.frame(width: 20, height: 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, CGFloat(6 + indent * 12))
            .padding(.trailing, 7)
            .padding(.vertical, 2)
            .overlay {
                if !isInlineRenaming && !isLifted {
                    SidebarItemInteractionOverlay(
                        dragSession: dragSession,
                        onClick: { _ in
                            withAnimation(.easeInOut(duration: 0.14)) {
                                store.toggleFolderExpanded(id: folder.id)
                            }
                        },
                        onDoubleClick: {
                            store.beginFolderRename(folderID: folder.id)
                        },
                        onStartDrag: { itemFrame, cursor in
                            let visual = DraggedFolderVisual(
                                folderID: folder.id,
                                name: folder.name,
                                isExpanded: folder.isExpanded,
                                isDarkBackground: palette.isDarkTheme
                            )
                            dragSession.beginFolderDrag(
                                folderID: folder.id,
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

            if isHovered && !isInlineRenaming {
                Button {
                    store.presentCommandBar(mode: .newTabInFolder(folder.id))
                } label: {
                    Image(systemName: "plus")
                        .font(store.appearanceSettings.uiSymbolFont(size: max(11, fontSize * 0.8), role: .emphasis))
                        .foregroundStyle(labelColor.opacity(0.9))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 7)
                .help("New Tab in \(folder.name)")
            }
        }
    }
}

/// Small right-corner triangle indicator (`◢` when expanded, `▸` when collapsed) matching #88's pill folder header.
private struct FolderDisclosureTriangle: Shape {
    let isExpanded: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if isExpanded {
            // Bottom-right corner triangle (◢) matching the reference design
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        } else {
            // Right-pointing triangle (▸) when collapsed
            path.move(to: CGPoint(x: rect.minX + rect.width * 0.15, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.15, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
