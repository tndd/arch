import SwiftUI

extension AppearanceSettings {
    internal var sidebarRowFontSize: CGFloat { CGFloat(sidebarFontSize) }
    internal var sidebarUIScale: CGFloat { CGFloat(uiScale) * 1.2 }
    /// Sidebar tab & folder icon size matched cleanly to the sidebar text height.
    internal var sidebarRowIconSize: CGFloat { max(13.0, (sidebarRowFontSize * 1.05).rounded()) }
}

/// ドラッグ先の判定に使う、一覧の中での各区画の位置。
internal final class SidebarSectionFrames {
    var pinnedHeader: CGRect = .zero
    var pinned: CGRect = .zero
    var pinnedTopTabs: CGRect = .zero
    var todayDivider: CGRect = .zero
    var today: CGRect = .zero
}

/// 1 スペース分の一覧が見せる内容。選択中でない間は控えを見せ、タブの更新のたびに裏で描き直さない。
@Observable
@MainActor
internal final class SidebarPageModel {
    let id: UUID
    @ObservationIgnored let sections = SidebarSectionFrames()
    @ObservationIgnored private var latest: Space
    private var revision = 0

    init(space: Space) {
        id = space.id
        latest = space
    }

    func space(in store: BrowserStore) -> Space {
        if store.activeSpaceID == id, let live = store.spaces.first(where: { $0.id == id }) {
            latest = live
        } else {
            _ = revision
        }
        return latest
    }

    /// 控えを今の内容に合わせる。変わった時だけ `true`。
    @discardableResult
    func refresh(from store: BrowserStore) -> Bool {
        guard store.activeSpaceID != id,
              let live = store.spaces.first(where: { $0.id == id }), live != latest else { return false }
        latest = live
        revision += 1
        return true
    }
}

/// スペース見出し・ストック・フローからなる 1 スペース分の一覧。
internal struct SidebarSpacePageView: View {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let model: SidebarPageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabFlightNamespace

    private var fontSize: CGFloat { store.appearanceSettings.sidebarRowFontSize }
    private var uiScale: CGFloat { store.appearanceSettings.sidebarUIScale }
    private var rowIconSize: CGFloat { store.appearanceSettings.sidebarRowIconSize }
    /// ドラッグの影響を受けるのは選択中の一覧だけ。
    private var isDragging: Bool { store.activeSpaceID == model.id && dragSession.isDragging }

    var body: some View {
        let space = model.space(in: store)
        let palette = SidebarThemePalette(isDarkTheme: space.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode))

        content(space: space, palette: palette)
            .overlay(alignment: .topLeading) {
                DelightBurstLayer(store: store, spaceID: model.id, palette: palette)
            }
            .foregroundStyle(palette.primaryText)
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            .animation(reduceMotion || isDragging ? nil : .easeInOut(duration: 0.18), value: space.activeTabID)
            .frame(width: max(120, store.sidebarWidth - 16), alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .coordinateSpace(name: SidebarDragSpace.name)
            .padding(SidebarSpacePagerNSView.halo)
    }

    private func content(space: Space, palette: SidebarThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Isolated space header (local hover state, click to collapse/expand pinned section)
            SidebarSpaceHeaderRowView(store: store, space: space, fontSize: fontSize, uiScale: uiScale, palette: palette)
                .onSidebarFrameChange { model.sections.pinnedHeader = $0 }

            let hasPinnedContent = !space.topLevelPinnedTabs.isEmpty || !space.childFolders(of: nil).isEmpty
            if (!space.isPinnedSectionCollapsed && hasPinnedContent) || isDragging {
                pinnedSection(space: space, palette: palette)
                    .onSidebarFrameChange { model.sections.pinned = $0 }
                    .onDisappear {
                        model.sections.pinned = .zero
                        model.sections.pinnedTopTabs = .zero
                    }
            }

            SidebarTodayDividerView(
                store: store, showsClear: !space.todayTabs.isEmpty, fontSize: fontSize, palette: palette
            )
            .onSidebarFrameChange { model.sections.todayDivider = $0 }

            newTabButton(palette: palette)

            todaySection(space: space, palette: palette)
                .onSidebarFrameChange { model.sections.today = $0 }
        }
    }

    private func row(_ tab: BrowserTab, in space: Space, section: DropSectionKind, palette: SidebarThemePalette) -> some View {
        SidebarTabRowView(
            store: store,
            dragSession: dragSession,
            tab: tab,
            isSelected: space.activeTabID == tab.id,
            isInSplit: space.split?.contains(tab.id) == true,
            section: section,
            indentLevel: 0,
            fontSize: fontSize,
            rowIconSize: rowIconSize,
            uiScale: uiScale,
            sidebarWidth: store.sidebarWidth,
            palette: palette,
            tabFlightNamespace: tabFlightNamespace
        )
    }

    // MARK: - Pinned Section & Folders (Zero AnyView Type Erasure)

    private func pinnedSection(space: Space, palette: SidebarThemePalette) -> some View {
        let base = space.topLevelPinnedTabs
        let topPinned = isDragging ? dragSession.projectedPinnedTabs(base: base, folderID: nil, store: store) : base

        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(topPinned) { tab in
                    row(tab, in: space, section: .pinned(folderID: nil), palette: palette)
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
            .onSidebarFrameChange { model.sections.pinnedTopTabs = $0 }

            ForEach(space.childFolders(of: nil)) { folder in
                FolderTreeView(
                    store: store,
                    dragSession: dragSession,
                    space: space,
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
        .frame(maxWidth: .infinity, minHeight: isDragging ? 24 : 0, alignment: .topLeading)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: dragSession.previewTarget)
    }

    // MARK: - New Tab and Today Tabs

    private func newTabButton(palette: SidebarThemePalette) -> some View {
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

    private func todaySection(space: Space, palette: SidebarThemePalette) -> some View {
        let base = space.todayTabs
        let todayTabs = isDragging ? dragSession.projectedTodayTabs(base: base, store: store) : base

        return VStack(spacing: 4) {
            ForEach(todayTabs) { tab in
                row(tab, in: space, section: .today, palette: palette)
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
        .animation(reduceMotion || isDragging ? nil : .spring(response: 0.27, dampingFraction: 0.88),
                   value: todayTabs.map(\.id))
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
    }
}

extension View {
    fileprivate func onSidebarFrameChange(_ action: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SidebarDragSpace.name))
        } action: { frame in
            action(frame)
        }
    }
}
