import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Isolated Tab Row View (Local Hover State — Hovering 1 Row Never Diffs Siblings)

internal struct SidebarTabRowView: View {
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
                tabRowBody(indent: indentLevel, selected: isSelected, hovered: isHovered, interactive: true)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .transition(.identity)
        .matchedGeometryEffect(id: tab.id, in: tabFlightNamespace)
        .onHover { hovering in
            isHovered = hovering
        }
        .onDrag({
            dragSession.beginDraggingTab(tab.id)
            return NSItemProvider(object: tab.id.uuidString as NSString)
        }, preview: {
            tabRowBody(indent: 0, selected: true, hovered: false, interactive: false)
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

    private func tabRowBody(indent: Int, selected: Bool, hovered: Bool, interactive: Bool) -> some View {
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

        let labelContent = HStack(spacing: isAwayFromPinned ? 6 : 8) {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        // Use a dedicated Button for row selection alongside sibling close/sleep Buttons so
        // macOS SwiftUI never lets .onDrag/.onDrop/nested Button arbitration swallow clicks (#61).
        return HStack(spacing: 4) {
            if interactive {
                Button {
                    store.selectTab(tab.id)
                } label: {
                    labelContent
                }
                .buttonStyle(.plain)
            } else {
                labelContent
            }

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

internal struct SidebarTabContextMenuContent: View {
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
