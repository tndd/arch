import AppKit
import SwiftUI

internal struct FolderTreeView: View, Equatable {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let space: Space
    let folder: TabFolder
    let depth: Int
    let fontSize: CGFloat
    let iconSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    @State private var isHovered: Bool = false
    @State private var draftFolderName: String = ""

    /// フォルダの中に関わらない変化（フローのタブの題名など）では計算し直さない。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.dragSession === rhs.dragSession && lhs.folder == rhs.folder
            && lhs.depth == rhs.depth && lhs.fontSize == rhs.fontSize && lhs.iconSize == rhs.iconSize
            && lhs.uiScale == rhs.uiScale && lhs.palette.isDarkTheme == rhs.palette.isDarkTheme
            && lhs.space.id == rhs.space.id && lhs.space.activeTabID == rhs.space.activeTabID
            && lhs.space.split == rhs.space.split && lhs.space.folders == rhs.space.folders
            && lhs.space.pinnedTabs == rhs.space.pinnedTabs
    }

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
                let baseTabs = space.tabs(inFolder: folder.id)
                let childTabs = store.activeSpaceID == space.id
                    ? dragSession.projectedPinnedTabs(base: baseTabs, folderID: folder.id, store: store)
                    : baseTabs
                let childFolders = space.childFolders(of: folder.id)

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
                                    isSelected: space.activeTabID == tab.id,
                                    isInSplit: space.split?.contains(tab.id) == true,
                                    indentLevel: 0,
                                    fontSize: fontSize,
                                    rowIconSize: iconSize,
                                    uiScale: uiScale,
                                    palette: palette
                                )
                                .equatable()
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
                                space: space,
                                folder: sub,
                                depth: 0,
                                fontSize: fontSize,
                                iconSize: iconSize,
                                uiScale: uiScale,
                                palette: palette
                            )
                            .equatable()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8.5)
                .overlay(alignment: .leading) {
                    // 縦線をレイアウト計算に参加させず、子要素の実寸に合わせる。
                    Capsule(style: .continuous)
                        .fill(folderAccentColor.opacity(palette.isDarkTheme ? 0.80 : 0.88))
                        .frame(width: 2.5)
                        .padding(.vertical, 3)
                        .allowsHitTesting(false)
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
                                .foregroundStyle(palette.primaryText)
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
                .help(L10n.tr("「\(folder.name)」に新規タブ"))
            }
        }
    }
}

/// Small right-corner triangle indicator (`◢` when expanded, `▸` when collapsed) matching #88's pill folder header.
internal struct FolderDisclosureTriangle: Shape {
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
