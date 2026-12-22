import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
private final class SidebarDragSession {
    var draggingTabID: UUID?
    var draggingFolderID: UUID?
    var lastSwapTime: Date = .distantPast
    private var monitorTask: Task<Void, Never>?

    var isDragging: Bool {
        draggingTabID != nil || draggingFolderID != nil
    }

    func beginDraggingTab(_ id: UUID) {
        draggingTabID = id
        draggingFolderID = nil
        startReleaseMonitor()
    }

    func beginDraggingFolder(_ id: UUID) {
        draggingFolderID = id
        draggingTabID = nil
        startReleaseMonitor()
    }

    func canSwapNow() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastSwapTime) < 0.08 {
            return false
        }
        lastSwapTime = now
        return true
    }

    func endDrag(animated: Bool = true) {
        monitorTask?.cancel()
        monitorTask = nil
        if animated {
            withAnimation(.easeOut(duration: 0.14)) {
                draggingTabID = nil
                draggingFolderID = nil
            }
        } else {
            draggingTabID = nil
            draggingFolderID = nil
        }
    }

    /// Ensures the lifted state always settles even if the user cancels a drag outside the window or via Esc.
    private func startReleaseMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            while !Task.isCancelled {
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self?.endDrag()
                    return
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }
}

private struct TabLiveReorderDropDelegate: DropDelegate {
    let targetTabID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        guard let sourceID = dragSession.draggingTabID,
              sourceID != targetTabID,
              dragSession.canSwapNow() else {
            return
        }
        let sourceIsFavorite = store.activeSpace.tabs.first(where: { $0.id == sourceID })?.isFavorite == true
        let targetIsFavorite = store.activeSpace.tabs.first(where: { $0.id == targetTabID })?.isFavorite == true
        if sourceIsFavorite && !targetIsFavorite {
            // Avoid LazyVGrid fade-out ghost when moving directly from Favorites onto a Pinned/Today tab
            store.reorderOrMoveTab(sourceID, onto: targetTabID)
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderOrMoveTab(sourceID, onto: targetTabID)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragSession.endDrag()
        return true
    }
}

private struct FavoritesAreaDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard let sourceID = dragSession.draggingTabID,
              let tab = store.activeSpace.tabs.first(where: { $0.id == sourceID }),
              !tab.isFavorite,
              dragSession.canSwapNow() else {
            return
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            store.moveTabToFavorites(sourceID, before: nil)
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

private struct PinnedSectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard dragSession.canSwapNow() else { return }
        if let sourceTabID = dragSession.draggingTabID,
           let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
           (!tab.isPinned || tab.isFavorite || tab.folderID != nil) {
            // Avoid LazyVGrid fade-out ghost when moving out of Favorites into Pinned
            if tab.isFavorite {
                store.moveTabToPinned(sourceTabID, folderID: nil, before: nil)
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.moveTabToPinned(sourceTabID, folderID: nil, before: nil)
                }
            }
        } else if let sourceFolderID = dragSession.draggingFolderID,
                  let folder = store.activeSpace.folders.first(where: { $0.id == sourceFolderID }),
                  folder.parentFolderID != nil {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveFolder(sourceFolderID, intoParent: nil)
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

private struct TodaySectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard let sourceTabID = dragSession.draggingTabID,
              let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
              (tab.isPinned || tab.isFavorite),
              dragSession.canSwapNow() else {
            return
        }
        if tab.isFavorite {
            store.moveTabToToday(sourceTabID, before: nil)
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveTabToToday(sourceTabID, before: nil)
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

private struct FolderLiveDropDelegate: DropDelegate {
    let targetFolderID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard dragSession.canSwapNow() else { return }

        if let sourceFolderID = dragSession.draggingFolderID,
           sourceFolderID != targetFolderID {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderFolder(sourceFolderID, onto: targetFolderID)
            }
        } else if let sourceTabID = dragSession.draggingTabID,
                  let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
                  tab.folderID != targetFolderID {
            if tab.isFavorite {
                store.moveTabToPinned(sourceTabID, folderID: targetFolderID, before: nil)
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.moveTabToPinned(sourceTabID, folderID: targetFolderID, before: nil)
                }
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

private struct SidebarThemePalette {
    let isDarkTheme: Bool
    let primaryText: Color
    let secondaryText: Color
    let surfaceFill: Color
    let activeSurfaceFill: Color

    init(isDarkTheme: Bool) {
        self.isDarkTheme = isDarkTheme
        self.primaryText = isDarkTheme ? .white.opacity(0.92) : .black.opacity(0.88)
        self.secondaryText = isDarkTheme ? .white.opacity(0.56) : .black.opacity(0.54)
        self.surfaceFill = isDarkTheme ? .white.opacity(0.09) : .black.opacity(0.065)
        self.activeSurfaceFill = isDarkTheme ? .white.opacity(0.20) : .white.opacity(0.75)
    }
}

public struct SidebarView: View {
    @Bindable public var store: BrowserStore
    @Namespace private var tabFlightNamespace
    @State private var dragSession = SidebarDragSession()
    @State private var isFavoritesDropTargeted: Bool = false
    @State private var isPinnedDropTargeted: Bool = false
    @State private var isTodayDropTargeted: Bool = false

    public init(store: BrowserStore) {
        self.store = store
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

    public var body: some View {
        let p = palette

        VStack(spacing: 8 * uiScale) {
            // Isolated header observer (canGoBack/canGoForward/isLoading ticks stay local)
            SidebarHeaderBarView(store: store, uiScale: uiScale, secondaryText: p.secondaryText)

            // Isolated URL bar observer (blockedCount/translation/site control stays local)
            SidebarURLBarView(
                store: store,
                fontSize: fontSize,
                uiScale: uiScale,
                palette: p
            )

            GeometryReader { scrollGeo in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !store.activeSpace.favoriteTabs.isEmpty || dragSession.draggingTabID != nil {
                            favoritesGrid(palette: p)
                        }

                        // Isolated space header (local hover state, click to collapse/expand pinned section)
                        SidebarSpaceHeaderRowView(
                            store: store,
                            fontSize: fontSize,
                            uiScale: uiScale,
                            palette: p
                        )
                        .onDrop(
                            of: [UTType.text],
                            delegate: PinnedSectionDropDelegate(
                                store: store,
                                dragSession: dragSession,
                                isTargeted: $isPinnedDropTargeted
                            )
                        )

                        let hasPinnedContent = !store.activeSpace.topLevelPinnedTabs.isEmpty
                            || !store.activeSpace.childFolders(of: nil).isEmpty
                        if (!store.activeSpace.isPinnedSectionCollapsed && hasPinnedContent) || dragSession.isDragging {
                            pinnedSection(palette: p)
                        }

                        todayDivider(palette: p)
                        newTabButton(palette: p)
                        todaySection(palette: p)

                        Spacer(minLength: 24)
                    }
                    .frame(minHeight: scrollGeo.size.height, alignment: .top)
                    .contentShape(Rectangle())
                    .contextMenu {
                        sidebarEmptyAreaContextMenu
                    }
                }
            }

            bottomArcBar(palette: p)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(width: store.sidebarWidth)
        .foregroundStyle(p.primaryText)
    }

    // MARK: - Favorites Grid (Live Spring Reordering — Lifts Original Tile)

    private func favoritesGrid(palette: SidebarThemePalette) -> some View {
        let colCount = max(2, min(4, appearance.favoriteColumns))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: colCount)
        let rawScale = CGFloat(appearance.uiScale)
        let tileHeight = (colCount >= 4 ? 42.0 : (colCount == 3 ? 46.0 : 52.0)) * rawScale
        let iconSize = (colCount >= 4 ? 17.5 : (colCount == 3 ? 19.0 : 20.5)) * rawScale

        return Group {
            if store.activeSpace.favoriteTabs.isEmpty {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .foregroundStyle(isFavoritesDropTargeted ? Color.accentColor : palette.secondaryText.opacity(0.4))
                    .frame(height: tileHeight)
                    .overlay {
                        Text("Drop to add to Favorites")
                            .font(store.appearanceSettings.uiFont(size: 11, role: .emphasis))
                            .foregroundStyle(palette.secondaryText)
                    }
            } else {
                LazyVGrid(columns: columns, spacing: 7) {
                    ForEach(store.activeSpace.favoriteTabs) { tab in
                        let isSelected = store.activeTab?.id == tab.id
                        let isLifted = dragSession.draggingTabID == tab.id

                        ZStack {
                            if isLifted {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(palette.surfaceFill.opacity(0.35))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                            .foregroundStyle(palette.primaryText.opacity(0.22))
                                    )
                                    .frame(maxWidth: .infinity)
                                    .frame(height: tileHeight)
                            } else {
                                favoriteTileContent(tab: tab, isSelected: isSelected, tileHeight: tileHeight, iconSize: iconSize, palette: palette)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                        .transition(.identity)
                        .onTapGesture {
                            store.selectTab(tab.id)
                        }
                        .help(tab.displayTitle)
                        .onDrag({
                            dragSession.beginDraggingTab(tab.id)
                            return NSItemProvider(object: tab.id.uuidString as NSString)
                        }, preview: {
                            favoriteTileContent(tab: tab, isSelected: true, tileHeight: tileHeight, iconSize: iconSize, palette: palette)
                                .frame(width: max(56, (store.sidebarWidth - 32) / CGFloat(colCount)))
                                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                        })
                        .onDrop(
                            of: [UTType.text],
                            delegate: TabLiveReorderDropDelegate(
                                targetTabID: tab.id,
                                store: store,
                                dragSession: dragSession
                            )
                        )
                        .contextMenu {
                            SidebarTabContextMenuContent(store: store, tab: tab)
                        }
                    }
                }
            }
        }
        .onDrop(
            of: [UTType.text],
            delegate: FavoritesAreaDropDelegate(
                store: store,
                dragSession: dragSession,
                isTargeted: $isFavoritesDropTargeted
            )
        )
    }

    private func favoriteTileContent(tab: BrowserTab, isSelected: Bool, tileHeight: CGFloat, iconSize: CGFloat, palette: SidebarThemePalette) -> some View {
        return FavoriteTileCardView(
            host: URLResolver.host(for: tab.homeURL ?? tab.url),
            iconURL: tab.pinnedFaviconURL ?? tab.faviconURL,
            fallbackText: tab.displayTitle,
            isSelected: isSelected,
            tileHeight: tileHeight,
            iconSize: iconSize,
            palette: palette
        )
    }

    // MARK: - Pinned Section & Folders (Zero AnyView Type Erasure)

    private func pinnedSection(palette: SidebarThemePalette) -> some View {
        let topPinned = store.activeSpace.topLevelPinnedTabs
        let rootFolders = store.activeSpace.childFolders(of: nil)

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(topPinned) { tab in
                SidebarTabRowView(
                    store: store,
                    dragSession: dragSession,
                    tab: tab,
                    indentLevel: 0,
                    fontSize: fontSize,
                    rowIconSize: rowIconSize,
                    uiScale: uiScale,
                    sidebarWidth: store.sidebarWidth,
                    palette: palette,
                    tabFlightNamespace: tabFlightNamespace
                )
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
        .background(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isPinnedDropTargeted && dragSession.isDragging ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1)
        )
        .onDrop(
            of: [UTType.text],
            delegate: PinnedSectionDropDelegate(
                store: store,
                dragSession: dragSession,
                isTargeted: $isPinnedDropTargeted
            )
        )
    }

    // MARK: - Divider, New Tab, and Today Tabs

    private func todayDivider(palette: SidebarThemePalette) -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(palette.secondaryText.opacity(0.22))
                .frame(height: 1)

            if !store.activeSpace.todayTabs.isEmpty {
                Button("Clear") {
                    store.clearTodayTabs()
                }
                .font(store.appearanceSettings.uiFont(size: max(10, fontSize - 2.5), role: .emphasis))
                .foregroundStyle(palette.secondaryText)
                .buttonStyle(.plain)
                .help("Clear unpinned Today tabs (⌘⇧K)")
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
                Text("New Tab")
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
        VStack(spacing: 4) {
            ForEach(store.activeSpace.todayTabs) { tab in
                SidebarTabRowView(
                    store: store,
                    dragSession: dragSession,
                    tab: tab,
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
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isTodayDropTargeted && dragSession.isDragging ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1)
        )
        .onDrop(
            of: [UTType.text],
            delegate: TodaySectionDropDelegate(
                store: store,
                dragSession: dragSession,
                isTargeted: $isTodayDropTargeted
            )
        )
    }

    // MARK: - Empty Sidebar Area Context Menu

    @ViewBuilder
    private var sidebarEmptyAreaContextMenu: some View {
        Button("New Folder… (⌘⇧F)") {
            store.presentNewFolderSheet(parentFolderID: nil)
        }
        Button("New Tab (⌘T)") {
            store.presentCommandBar(mode: .newTab)
        }
        Divider()
        if !store.activeSpace.todayTabs.isEmpty {
            Button("Clear Today Tabs (⌘⇧K)") {
                store.clearTodayTabs()
            }
            Divider()
        }
        Button("Edit Space \"\(store.activeSpace.name)\"…") {
            store.editingSpaceID = store.activeSpaceID
            store.isSpaceEditorPresented = true
        }
        Button("New Space… (⌘⇧N)") {
            store.editingSpaceID = nil
            store.isSpaceEditorPresented = true
        }
    }

    // MARK: - Bottom Bar (Left: History Drawer, Center: Centered Spaces, Right: New Space +)

    private func bottomArcBar(palette: SidebarThemePalette) -> some View {
        ZStack {
            HStack(spacing: 5) {
                ForEach(store.activeSpaces) { space in
                    let isSelected = space.id == store.activeSpaceID
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.selectSpace(space.id)
                        }
                    } label: {
                        if isSelected {
                            Image(systemName: space.iconName)
                                .font(store.appearanceSettings.uiSymbolFont(size: 11.5 * uiScale, role: .label))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 22, height: 22)
                                .background(palette.activeSurfaceFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                        } else {
                            Circle()
                                .fill(palette.secondaryText.opacity(0.65))
                                .frame(width: 5.5, height: 5.5)
                                .frame(width: 16, height: 22)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help("\(space.name) (Isolated Cookies)")
                    .contextMenu {
                        Button("Edit Space…") {
                            store.editingSpaceID = space.id
                            store.isSpaceEditorPresented = true
                        }
                        if store.activeSpaces.count > 1 {
                            Divider()
                            Button("Archive Space") {
                                store.archiveSpace(space.id)
                            }
                            Button("Delete Space", role: .destructive) {
                                store.deleteSpace(space.id)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)

            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer()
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
                .help("Library — Spaces & History (⌘Y)")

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
                .help("New Space (⌘⇧N)")
            }
        }
        .frame(height: 24)
        .padding(.horizontal, 2)
        .background(WindowDragRegionView())
    }
}

// MARK: - Isolated Header Bar (Prevents Navigation/Loading State from Invalidating Tab List)

private struct SidebarHeaderBarView: View {
    let store: BrowserStore
    let uiScale: CGFloat
    let secondaryText: Color

    private var activeRuntime: TabRuntimeState? {
        guard let tab = store.activeTab else { return nil }
        return store.runtimeState(for: tab.id)
    }

    var body: some View {
        HStack(spacing: 3) {
            Color.clear
                .frame(width: 68, height: 22)

            Spacer(minLength: 4)

            headerIconButton(
                systemName: "arrow.left",
                disabled: !(activeRuntime?.canGoBack ?? false),
                help: "Back (⌘[)"
            ) {
                store.goBack()
            }

            headerIconButton(
                systemName: "arrow.right",
                disabled: !(activeRuntime?.canGoForward ?? false),
                help: "Forward (⌘])"
            ) {
                store.goForward()
            }

            headerIconButton(
                systemName: (activeRuntime?.isLoading ?? false) ? "xmark" : "arrow.clockwise",
                help: "Reload (⌘R)"
            ) {
                store.reloadOrStop()
            }

            headerIconButton(
                systemName: "sidebar.left",
                help: "Hide Sidebar (⌘S)"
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

// MARK: - Isolated URL Pill (Prevents AdBlock Counter / Popover State from Invalidating Tab List)

private struct SidebarURLBarView: View {
    @Bindable var store: BrowserStore
    let fontSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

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

        HStack(spacing: 3) {
            Text(store.activeHost ?? (store.activeURLString.isEmpty ? "Search or enter URL..." : store.activeURLString))
                .font(store.appearanceSettings.uiFont(size: max(11, fontSize - 0.5), role: .body))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(store.activeURLString.isEmpty ? palette.secondaryText : palette.primaryText.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    store.presentCommandBar(mode: .editCurrentURL)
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
                .help("Site Control Center (Ad Blocker, Dark Mode & Passwords)")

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
                    .help("Bitwarden Passwords & Passkeys")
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
                                    isTranslated
                                        ? Color.accentColor
                                        : (store.isTranslationPopoverPresented ? palette.primaryText : palette.secondaryText)
                                )
                        }
                    }
                    .frame(width: 22, height: 20)
                    .background(
                        (store.isTranslationPopoverPresented || isTranslated) ? palette.activeSurfaceFill : .clear,
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isTranslated ? "Translated — click for options (⌘⇧T)" : "Translate this page (⌘⇧T)")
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
    }
}

// MARK: - Favorite Tile Card (Arc-style Favicon-Tinted Selected Border & Fill)

private struct FavoriteTileCardView: View {
    let host: String?
    let iconURL: URL?
    let fallbackText: String
    let isSelected: Bool
    let tileHeight: CGFloat
    let iconSize: CGFloat
    let palette: SidebarThemePalette

    @State private var accentColor: Color?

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
                }
            } else {
                shape.fill(palette.surfaceFill)
            }
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(
                    resolvedAccent.opacity(palette.isDarkTheme ? 0.92 : 0.82),
                    lineWidth: 2.0
                )
            }
        }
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

private struct SidebarSpaceHeaderRowView: View {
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
            .help(isCollapsed ? "Expand Pinned Tabs" : "Collapse Pinned Tabs")

            Menu {
                Button("New Folder… (⌘⇧F)") {
                    store.presentNewFolderSheet(parentFolderID: nil)
                }
                Button("Edit Space…") {
                    store.editingSpaceID = store.activeSpaceID
                    store.isSpaceEditorPresented = true
                }
                Button("New Space… (⌘⇧N)") {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                }
                if !store.activeSpace.todayTabs.isEmpty {
                    Divider()
                    Button("Clear Today Tabs (⌘⇧K)") {
                        store.clearTodayTabs()
                    }
                }
                if store.activeSpaces.count > 1 {
                    Divider()
                    Button {
                        store.archiveSpace(store.activeSpaceID)
                    } label: {
                        Label("Archive Space", systemImage: "archivebox")
                    }
                    Button("Delete Space", role: .destructive) {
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
            .allowsHitTesting(isHovered)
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

// MARK: - Isolated Tab Row View (Local Hover State — Hovering 1 Row Never Diffs Siblings)

private struct SidebarTabRowView: View {
    let store: BrowserStore
    @Bindable var dragSession: SidebarDragSession
    let tab: BrowserTab
    let indentLevel: Int
    let fontSize: CGFloat
    let rowIconSize: CGFloat
    let uiScale: CGFloat
    let sidebarWidth: CGFloat
    let palette: SidebarThemePalette
    let tabFlightNamespace: Namespace.ID

    @State private var isHovered: Bool = false

    private var isSelected: Bool {
        store.activeTab?.id == tab.id
    }

    private var isLifted: Bool {
        dragSession.draggingTabID == tab.id
    }

    private var runtime: TabRuntimeState? {
        store.runtimeState(for: tab.id)
    }

    private var isLoaded: Bool {
        store.isTabLoaded(tab.id)
    }

    var body: some View {
        ZStack {
            if isLifted {
                RoundedRectangle(cornerRadius: 8)
                    .fill(palette.surfaceFill.opacity(0.32))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(palette.primaryText.opacity(0.2))
                    )
                    .frame(height: max(28, fontSize + 12 * uiScale))
                    .padding(.leading, CGFloat(indentLevel * 14))
            } else {
                tabRowBody(indent: indentLevel, selected: isSelected, hovered: isHovered)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .transition(.identity)
        .matchedGeometryEffect(id: tab.id, in: tabFlightNamespace)
        .onTapGesture {
            store.selectTab(tab.id)
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .onDrag({
            dragSession.beginDraggingTab(tab.id)
            return NSItemProvider(object: tab.id.uuidString as NSString)
        }, preview: {
            tabRowBody(indent: 0, selected: true, hovered: false)
                .frame(width: max(160, sidebarWidth - 20))
                .background(store.activeSpace.primaryColor.color.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        })
        .onDrop(
            of: [UTType.text],
            delegate: TabLiveReorderDropDelegate(
                targetTabID: tab.id,
                store: store,
                dragSession: dragSession
            )
        )
        .contextMenu {
            SidebarTabContextMenuContent(store: store, tab: tab)
        }
    }

    private func tabRowBody(indent: Int, selected: Bool, hovered: Bool) -> some View {
        let rt = runtime
        let loaded = isLoaded
        let isAwayFromPinned = tab.isPinned && tab.isAwayFromPinnedURL(currentURLString: rt?.url?.absoluteString ?? tab.urlString)
        let rowTitle: String = {
            if isAwayFromPinned {
                if let liveTitle = rt?.title, !liveTitle.isEmpty {
                    return liveTitle
                }
                return tab.displayTitle
            }
            if tab.isPinned, let pinnedTitle = tab.pinnedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pinnedTitle.isEmpty {
                return pinnedTitle
            }
            if let liveTitle = rt?.title, !liveTitle.isEmpty {
                return liveTitle
            }
            return tab.displayTitle
        }()

        return HStack(spacing: isAwayFromPinned ? 6 : 8) {
            if rt?.isLoading == true {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: rowIconSize, height: rowIconSize)
            } else {
                FaviconView(
                    host: URLResolver.host(for: tab.isPinned ? (tab.homeURL ?? tab.url) : (rt?.url ?? tab.url)),
                    iconURL: tab.isPinned ? (tab.pinnedFaviconURL ?? tab.faviconURL) : tab.faviconURL,
                    fallbackText: rowTitle,
                    size: rowIconSize,
                    isDarkBackground: palette.isDarkTheme
                )
                .opacity((tab.isPinned && !loaded && !selected) ? 0.72 : 1.0)
            }

            if isAwayFromPinned {
                Text("/")
                    .font(.system(size: max(12, fontSize * 1.04), weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.secondaryText.opacity(0.75))
            }

            Text(rowTitle)
                .font(store.appearanceSettings.uiFont(size: fontSize, role: selected ? .emphasis : .body))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(
                    selected
                        ? palette.primaryText
                        : palette.primaryText.opacity((tab.isPinned && !loaded) ? 0.68 : 0.86)
                )

            Spacer(minLength: 4)

            if tab.isPinned {
                if hovered {
                    if loaded || isAwayFromPinned {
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
                        .help("Return to pinned URL (⌘W)")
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
                        .help("Remove Tab")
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
                .help("Remove Tab")
            }
        }
        .padding(.leading, CGFloat(8 + indent * 14))
        .padding(.trailing, 7)
        .padding(.vertical, 6 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? palette.activeSurfaceFill : (hovered ? palette.surfaceFill.opacity(0.7) : .clear))
        )
    }
}

private struct SidebarTabContextMenuContent: View {
    let store: BrowserStore
    let tab: BrowserTab

    var body: some View {
        Button(tab.isPinned ? "Unpin Tab (⌘D)" : "Pin Tab (⌘D)") {
            store.togglePin(tabID: tab.id)
        }
        Button(tab.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            store.toggleFavorite(tabID: tab.id)
        }

        Menu("Move to Folder") {
            if tab.folderID != nil {
                Button("Top Level (Pinned)") {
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
            Button("New Folder…") {
                store.presentNewFolderSheet(parentFolderID: nil)
            }
        }

        if tab.canResetToPinnedURL {
            Button("Reset to Pinned URL") {
                store.resetTabToPinnedURL(tabID: tab.id)
            }
        }

        Divider()

        Button("Copy URL") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tab.urlString, forType: .string)
            store.showToast("Copied URL")
        }

        Button("Open in Safari") {
            if let url = tab.url {
                _ = MediaCompatibility.openInSafari(url)
            }
        }

        Divider()

        if tab.isPinned || tab.isFavorite {
            if store.isTabLoaded(tab.id) {
                Button("Unload Tab (Sleep)") {
                    store.closeOrSleepTab(tab.id)
                }
            }
            Button("Delete Permanently", role: .destructive) {
                store.deleteTab(tab.id)
            }
        } else {
            Button("Close Tab", role: .destructive) {
                store.deleteTab(tab.id)
            }
        }
    }
}

// MARK: - Isolated Recursive Folder Tree (Local Hover State, Zero AnyView)

private struct FolderTreeView: View {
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
    @State private var isDropTargeted: Bool = false

    private var isLifted: Bool {
        dragSession.draggingFolderID == folder.id
    }

    private var isInlineRenaming: Bool {
        store.inlineRenamingFolderID == folder.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                if isLifted {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.surfaceFill.opacity(0.32))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .foregroundStyle(palette.primaryText.opacity(0.2))
                        )
                        .frame(height: max(28, fontSize + 12 * uiScale))
                        .padding(.leading, CGFloat(depth * 14))
                } else {
                    folderRowBody(indent: depth)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture {
                guard !isInlineRenaming else { return }
                withAnimation(.easeInOut(duration: 0.14)) {
                    store.toggleFolderExpanded(id: folder.id)
                }
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .onDrag({
                dragSession.beginDraggingFolder(folder.id)
                return NSItemProvider(object: folder.id.uuidString as NSString)
            }, preview: {
                folderRowBody(indent: 0)
                    .frame(width: max(160, sidebarWidth - 20))
                    .background(store.activeSpace.primaryColor.color.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            })
            .onDrop(
                of: [UTType.text],
                delegate: FolderLiveDropDelegate(
                    targetFolderID: folder.id,
                    store: store,
                    dragSession: dragSession,
                    isTargeted: $isDropTargeted
                )
            )
            .contextMenu {
                Button("New Tab in Folder…") {
                    store.presentCommandBar(mode: .newTabInFolder(folder.id))
                }
                Button("New Subfolder") {
                    store.presentNewFolderSheet(parentFolderID: folder.id)
                }
                Button("Rename Folder") {
                    store.presentRenameFolderSheet(folderID: folder.id)
                }
                if folder.parentFolderID != nil {
                    Button("Move Folder to Top Level") {
                        store.moveFolder(folder.id, intoParent: nil)
                    }
                }
                Divider()
                Button("Delete Folder", role: .destructive) {
                    store.deleteFolder(id: folder.id)
                }
            }

            if folder.isExpanded && !isLifted {
                let childTabs = store.activeSpace.tabs(inFolder: folder.id)
                let childFolders = store.activeSpace.childFolders(of: folder.id)

                if childTabs.isEmpty && childFolders.isEmpty {
                    Text("Empty folder — drag tabs here")
                        .font(store.appearanceSettings.uiFont(size: max(10, fontSize - 2.5), role: .body))
                        .foregroundStyle(palette.secondaryText.opacity(0.55))
                        .padding(.leading, CGFloat(28 + depth * 14))
                        .padding(.vertical, 3)
                } else {
                    ForEach(childTabs) { tab in
                        SidebarTabRowView(
                            store: store,
                            dragSession: dragSession,
                            tab: tab,
                            indentLevel: depth + 1,
                            fontSize: fontSize,
                            rowIconSize: iconSize,
                            uiScale: uiScale,
                            sidebarWidth: sidebarWidth,
                            palette: palette,
                            tabFlightNamespace: tabFlightNamespace
                        )
                    }
                    ForEach(childFolders) { sub in
                        FolderTreeView(
                            store: store,
                            dragSession: dragSession,
                            folder: sub,
                            depth: depth + 1,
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
        }
    }

    private func folderRowBody(indent: Int) -> some View {
        HStack(spacing: 8) {
            ArcFolderIconView(isOpen: folder.isExpanded, size: max(18, iconSize + 4))

            if isInlineRenaming {
                InlineRenameTextField(
                    initialText: folder.name,
                    fontSize: fontSize,
                    isDarkTheme: palette.isDarkTheme,
                    onCommit: { newName in
                        store.commitInlineFolderRename(folderID: folder.id, newName: newName)
                    },
                    onCancel: {
                        store.cancelInlineFolderRename(folderID: folder.id)
                    }
                )
                .frame(height: fontSize + 6)
            } else {
                Text(folder.name)
                    .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                    .lineLimit(1)
                    .foregroundStyle(palette.primaryText.opacity(0.92))
            }

            Spacer(minLength: 4)

            if isHovered && !isInlineRenaming {
                Button {
                    store.presentCommandBar(mode: .newTabInFolder(folder.id))
                } label: {
                    Image(systemName: "plus")
                        .font(store.appearanceSettings.uiSymbolFont(size: max(10, fontSize * 0.75), role: .label))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 17, height: 17)
                }
                .buttonStyle(.plain)
                .help("New Tab in \(folder.name)")
            }
        }
        .padding(.leading, CGFloat(8 + indent * 14))
        .padding(.trailing, 7)
        .padding(.vertical, 6 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.28) : (isHovered ? palette.surfaceFill.opacity(0.7) : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isDropTargeted ? Color.accentColor : .clear, lineWidth: 1.5)
        )
    }
}
