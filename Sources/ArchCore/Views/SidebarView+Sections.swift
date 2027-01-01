import AppKit
import SwiftUI

extension SidebarView {
    internal func favoritesGrid(palette: SidebarThemePalette) -> some View {
        let gm = gridMetrics
        let columns = Array(repeating: GridItem(.flexible(), spacing: gm.spacing), count: gm.columns)
        let tileHeight = gm.tileHeight
        let iconSize = gm.iconSize

        let projectedFavs = dragSession.projectedFavorites(base: store.sharedFavorites, store: store)

        return Group {
            if projectedFavs.isEmpty {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.surfaceFill.opacity(0.42))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(palette.primaryText.opacity(0.22))
                    )
                    .frame(height: tileHeight)
                    .overlay {
                        Text(L10n.string("sidebar.dropToAddToGrid"))
                            .font(store.appearanceSettings.uiFont(size: 11, role: .emphasis))
                            .foregroundStyle(palette.secondaryText)
                    }
            } else {
                LazyVGrid(columns: columns, spacing: gm.spacing) {
                    ForEach(projectedFavs) { tab in
                        let isSelected = store.activeTab?.id == tab.id
                        let isMultiSelected = store.isTabMultiSelected(tab.id)
                        let isLifted = dragSession.isDraggingTab(tab.id)

                        TabFeedbackScope { feedback in
                            favoriteTileContent(
                                tab: tab, feedback: feedback,
                                isSelected: isSelected,
                                tileHeight: tileHeight,
                                iconSize: iconSize,
                                palette: palette
                            )
                            .opacity(isLifted ? 0.24 : 1.0)
                            .overlay {
                                if isLifted {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.surfaceFill.opacity(0.32))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                                .foregroundStyle(palette.primaryText.opacity(0.28))
                                        )
                                        .allowsHitTesting(false)
                                } else if isMultiSelected {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.primaryText.opacity(0.32), lineWidth: 1.2)
                                        .allowsHitTesting(false)
                                }
                            }
                            .overlay {
                                if store.inlineRenamingTabID == tab.id {
                                    InlineRenameTextField(
                                        initialText: tab.displayTitle,
                                        fontSize: max(11, fontSize - 2),
                                        isDarkTheme: palette.isDarkTheme,
                                        onCommit: { newTitle in
                                            store.commitInlineTabRename(tabID: tab.id, newTitle: newTitle)
                                        },
                                        onCancel: {
                                            store.cancelInlineTabRename(tabID: tab.id)
                                        }
                                    )
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(palette.activeSurfaceFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } else if !isLifted {
                                    SidebarItemInteractionOverlay(
                                        dragSession: dragSession, feedback: feedback,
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
                                                title: tab.displayTitle,
                                                host: URLResolver.host(for: tab.homeURL ?? tab.url),
                                                iconURL: tab.pinnedFaviconURL ?? tab.faviconURL,
                                                count: ids.count,
                                                isDarkBackground: palette.isDarkTheme,
                                                startedAsTile: true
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
                        }
                        .overlay(alignment: .topTrailing) {
                            let tileMuted = store.isTabMuted(tab.id)
                            let tileAudible = store.isTabPlayingAudio(tab.id)
                            if (tileAudible || tileMuted) && !isLifted && store.inlineRenamingTabID != tab.id {
                                Button {
                                    store.toggleMuteTab(tab.id)
                                } label: {
                                    Image(systemName: tileMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(tileMuted ? palette.secondaryText : palette.primaryText)
                                        .frame(width: 18, height: 18)
                                        .background(
                                            palette.isDarkTheme ? Color.black.opacity(0.55) : Color.white.opacity(0.86),
                                            in: Circle()
                                        )
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .padding(3)
                                .help(tileMuted ? L10n.tr("ミュートを解除") : L10n.tr("タブをミュート"))
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if let profile = store.sessionProfile(for: tab), !isLifted {
                                Circle()
                                    .fill(profile.color.color)
                                    .frame(width: 7, height: 7)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(palette.isDarkTheme ? Color.black.opacity(0.6) : Color.white.opacity(0.9), lineWidth: 1)
                                    )
                                    .padding(5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                        .onHover { hovered in
                            store.warmup.handleFavoriteTileHoverChanged(tabID: tab.id, isHovered: hovered)
                        }
                        .onDisappear {
                            store.warmup.handleFavoriteTileHoverChanged(tabID: tab.id, isHovered: false)
                        }
                        .help(tab.displayTitle)
                        .themedContextMenu(
                            theme: { ThemedContextMenuTheme.from(store: store) },
                            entries: { SidebarTabContextMenuBuilder.entries(store: store, tab: tab, palette: palette) }
                        )
                    }
                }
                .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            }
        }
        // 並べ替え中の表示範囲を制限しつつ、外周の波紋に余白を残す。
        .clipShape(Rectangle().inset(by: -10))
    }

    internal func favoriteTileContent(tab: BrowserTab, feedback: TabFeedback, isSelected: Bool, tileHeight: CGFloat, iconSize: CGFloat, palette: SidebarThemePalette) -> some View {
        FavoriteTileCardView(
            host: URLResolver.host(for: tab.homeURL ?? tab.url),
            iconURL: tab.pinnedFaviconURL ?? tab.faviconURL,
            fallbackText: tab.displayTitle,
            isSelected: isSelected,
            tileHeight: tileHeight,
            iconSize: iconSize,
            palette: palette,
            feedback: feedback,
            pulseToken: store.pulses.token(for: tab.id),
            isPulseActive: store.pulses.isActive(tab.id)
        )
    }

    // MARK: - Pinned Section & Folders (Zero AnyView Type Erasure)

    internal func pinnedSection(palette: SidebarThemePalette) -> some View {
        let topPinned = dragSession.projectedPinnedTabs(
            base: store.activeSpace.topLevelPinnedTabs,
            folderID: nil,
            store: store
        )
        let rootFolders = store.activeSpace.childFolders(of: nil)

        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(topPinned) { tab in
                    SidebarTabRowView(
                        store: store,
                        dragSession: dragSession,
                        tab: tab,
                        section: .pinned(folderID: nil),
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
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(SidebarDragSpace.name))
            } action: { frame in
                dragSession.pinnedTopTabsFrame = frame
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
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
    }

    // MARK: - Divider, New Tab, and Today Tabs

    internal func todayDivider(palette: SidebarThemePalette) -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(palette.secondaryText.opacity(0.22))
                .frame(height: 1)

            if !store.activeSpace.todayTabs.isEmpty {
                let clearFontSize = max(10, fontSize - 2.5)
                Button {
                    store.clearTodayTabs()
                } label: {
                    HStack(spacing: 4) {
                        BroomIconShape()
                            .fill()
                            .frame(width: clearFontSize, height: clearFontSize)
                            .accessibilityHidden(true)
                        Text(L10n.string("sidebar.clearFlow"))
                    }
                }
                .font(store.appearanceSettings.uiFont(size: clearFontSize, role: .emphasis))
                .foregroundStyle(palette.secondaryText)
                .buttonStyle(.plain)
                .help("\(L10n.string("menu.clearFlowTabs")) (⌘⇧K)")
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 2)
    }

    internal func newTabButton(palette: SidebarThemePalette) -> some View {
        Button {
            store.presentCommandBar(mode: .newTab)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(store.appearanceSettings.uiSymbolFont(size: max(11, fontSize * 0.85), role: .label))
                    .frame(width: rowIconSize, height: rowIconSize)
                Text(L10n.string("sidebar.newTab"))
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

    internal func todaySection(palette: SidebarThemePalette) -> some View {
        let todayTabs = dragSession.projectedTodayTabs(base: store.activeSpace.todayTabs, store: store)

        return VStack(spacing: 4) {
            ForEach(todayTabs) { tab in
                SidebarTabRowView(
                    store: store,
                    dragSession: dragSession,
                    tab: tab,
                    section: .today,
                    indentLevel: 0,
                    fontSize: fontSize,
                    rowIconSize: rowIconSize,
                    uiScale: uiScale,
                    sidebarWidth: store.sidebarWidth,
                    palette: palette,
                    tabFlightNamespace: tabFlightNamespace
                )
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .top)
                            .combined(with: .opacity)
                            .combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .opacity
                    )
                )
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
        .animation(reduceMotion || dragSession.isDragging ? nil : .spring(response: 0.27, dampingFraction: 0.88),
                   value: todayTabs.map(\.id))
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
    }
}
