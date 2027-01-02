import AppKit
import SwiftUI

internal struct SidebarTabTitleLabel: View {
    let parts: (origin: String, navigatedCurrent: String?)
    let emphasized: Bool
    let dimmed: Bool
    let palette: SidebarThemePalette
    let appearance: AppearanceSettings
    let fontSize: CGFloat

    var body: some View {
        Group {
            if let current = parts.navigatedCurrent {
                Text(parts.origin).foregroundStyle(palette.secondaryText)
                    + Text("/").foregroundStyle(palette.secondaryText.opacity(0.72))
                    + Text(current).foregroundStyle(palette.primaryText.opacity(emphasized ? 1 : 0.88))
            } else {
                Text(parts.origin)
                    .foregroundStyle(palette.primaryText.opacity(emphasized ? 1 : (dimmed ? 0.68 : 0.86)))
            }
        }
        .font(appearance.uiFont(size: fontSize, role: emphasized ? .emphasis : .body))
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

// MARK: - Isolated Tab Row View (Local Hover State — Hovering 1 Row Never Diffs Siblings)

internal struct SidebarTabRowView: View, Equatable {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let tab: BrowserTab
    let isSelected: Bool
    let isInSplit: Bool
    let indentLevel: Int
    let fontSize: CGFloat
    let rowIconSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    @State private var feedback = TabFeedback()
    @State private var isHovered: Bool = false

    /// ほかの行の変化で一覧が計算し直されても、自分の見た目が同じなら何もしない。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.dragSession === rhs.dragSession
            && lhs.tab == rhs.tab && lhs.isSelected == rhs.isSelected && lhs.isInSplit == rhs.isInSplit
            && lhs.indentLevel == rhs.indentLevel && lhs.fontSize == rhs.fontSize
            && lhs.rowIconSize == rhs.rowIconSize && lhs.uiScale == rhs.uiScale
            && lhs.palette.isDarkTheme == rhs.palette.isDarkTheme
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
        store.pulses.token(for: tab.id)
    }

    private var isTabPulseActive: Bool {
        store.pulses.isActive(tab.id)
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

        let labelContent = rowLabel(
            titleParts: titleParts, rowTitle: rowTitle, iconHost: iconHost, iconURL: iconURL,
            emphasized: selected || multiSelected, selected: selected, loaded: loaded, isLoading: rt?.isLoading == true
        )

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
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.activeSurfaceFill.opacity(multiSelected ? 0.85 : 1))
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(multiSelected ? palette.activeSurfaceFill.opacity(0.85)
                            : (hovered ? palette.surfaceFill.opacity(0.7) : .clear))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        multiSelected ? palette.primaryText.opacity(0.24) : .clear,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )
            .modifier(TabFeedbackModifier(
                feedback: feedback, pulseToken: tabPulseToken, isPulseActive: isTabPulseActive,
                delight: store.delight
            ))
            .overlay {
                interactionOverlay(title: rowTitle, iconHost: iconHost, iconURL: iconURL)
            }

            trailingAccessories(hovered: hovered, selected: selected, showsAudio: showsAudioIndicator, isMuted: isMuted, isAwayFromPinned: isAwayFromPinned)
            .padding(.trailing, 7)
        }
    }

    private func rowLabel(
        titleParts: (origin: String, navigatedCurrent: String?), rowTitle: String, iconHost: String?, iconURL: URL?,
        emphasized: Bool, selected: Bool, loaded: Bool, isLoading: Bool
    ) -> some View {
        let sessionProfile = store.sessionProfile(for: tab)
        return HStack(spacing: 8) {
            if isLoading {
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
                            .help(L10n.tr("セッション: \(sessionProfile.name)"))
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
            } else {
                SidebarTabTitleLabel(
                    parts: titleParts, emphasized: emphasized,
                    dimmed: tab.isPinned && !loaded, palette: palette,
                    appearance: store.appearanceSettings, fontSize: fontSize
                )
            }

            if isInSplit {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: max(9, fontSize * 0.7)))
                    .foregroundStyle(palette.secondaryText)
                    .help(L10n.tr("分割表示中"))
            }

            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func interactionOverlay(title rowTitle: String, iconHost: String?, iconURL: URL?) -> some View {
        if !isInlineRenaming && !isLifted {
            // Cover the ENTIRE padded row (left indent, top/bottom padding, and label)
            // so clicking anywhere on the visible tab row activates or drags on the first click (#72).
            SidebarItemInteractionOverlay(
                dragSession: dragSession,
                feedback: feedback,
                tabID: tab.id,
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

    private func trailingAccessories(
        hovered: Bool, selected: Bool, showsAudio showsAudioIndicator: Bool, isMuted: Bool, isAwayFromPinned: Bool
    ) -> some View {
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
                .help(isMuted ? L10n.tr("ミュートを解除") : L10n.tr("タブをミュート"))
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
    }
}
