import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
                        if !store.sharedFavorites.isEmpty || dragSession.draggingTabID != nil {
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
            if store.sharedFavorites.isEmpty {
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
                    ForEach(store.sharedFavorites) { tab in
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
        .clipped()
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

    /// Shows the bottom-bar space indicator dots/pill only when more than one active Space exists (#66).
    nonisolated public static func shouldShowSpaceIndicator(activeSpaceCount: Int) -> Bool {
        activeSpaceCount > 1
    }

    // MARK: - Bottom Bar (Left: History Drawer, Center: Centered Spaces, Right: New Space +)

    private func bottomArcBar(palette: SidebarThemePalette) -> some View {
        ZStack {
            if Self.shouldShowSpaceIndicator(activeSpaceCount: store.activeSpaces.count) {
                HStack(spacing: 6) {
                    ForEach(store.activeSpaces) { space in
                        let isSelected = space.id == store.activeSpaceID
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.selectSpace(space.id)
                            }
                        } label: {
                            Capsule()
                                .fill(isSelected ? palette.primaryText.opacity(0.92) : palette.secondaryText.opacity(0.55))
                                .frame(width: isSelected ? 18 : 6, height: 6)
                                .frame(minWidth: isSelected ? 22 : 14, minHeight: 22)
                                .contentShape(Rectangle())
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
                .animation(.easeInOut(duration: 0.18), value: store.activeSpaceID)
                .padding(.horizontal, 28)
            }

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
