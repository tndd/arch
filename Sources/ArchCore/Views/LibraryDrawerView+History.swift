import AppKit
import SwiftUI

internal enum HistoryPanelSubTab: Equatable {
    case history
    case archive
}

/// Shared visual constants for the History & Archive timeline (#145).
private enum HistoryTimelineStyle {
    /// Dedicated warm orange accent for archive icons, marks, badges, and actions.
    static let archiveOrange = Color(.sRGB, red: 1.0, green: 0.62, blue: 0.16)
    /// Fixed width slot for the trailing Space badge so stack badges and marks align vertically
    /// even when Space names have different lengths.
    static let spaceBadgeSlotWidth: CGFloat = 80
}

/// Space-Tinted Glass timeline history & archive panel (#145).
/// Uses a flattened `LazyVStack` of precomputed rows (`HistoryTimelineRow`) with Google Inbox-style
/// consecutive domain bundling, row-local hover state, and synchronous initial state so Cmd+Y
/// renders background and rows in the very first frame.
internal struct HistoryTimelinePanelView: View {
    @Bindable var store: BrowserStore
    let surface: LibraryDrawerSurfacePalette
    @Binding var isOrganizeMode: Bool
    @Binding var keyboardSelectedID: UUID?
    let onClose: () -> Void

    @State private var activeTab: HistoryPanelSubTab = .history
    @State private var searchQuery: String = ""
    @State private var spaceFilter: HistorySpaceFilter = .all
    @State private var selectedIDs: Set<UUID> = []
    @State private var expandedBundleIDs: Set<String> = []
    @State private var cachedRows: [HistoryTimelineRow]
    @State private var hasDeletedSpaceEntries: Bool
    @State private var archivePulse: Bool = false
    @FocusState private var isSearchFocused: Bool

    init(
        store: BrowserStore,
        surface: LibraryDrawerSurfacePalette,
        isOrganizeMode: Binding<Bool>,
        keyboardSelectedID: Binding<UUID?>,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.surface = surface
        _isOrganizeMode = isOrganizeMode
        _keyboardSelectedID = keyboardSelectedID
        self.onClose = onClose

        // History tab shows all history entries (archived entries remain in history with an orange mark).
        let initialEntries = store.history
        let knownSpaceIDs = Set(store.spaces.map(\.id))
        let hasDeleted = initialEntries.contains { entry in
            guard let sid = entry.spaceID else { return true }
            return !knownSpaceIDs.contains(sid)
        }
        let initialRows = HistoryTimelineBuilder.buildRows(
            entries: initialEntries,
            spaces: store.spaces,
            query: "",
            spaceFilter: .all,
            bundleConsecutiveDomains: true,
            expandedBundleIDs: []
        )
        _cachedRows = State(initialValue: initialRows)
        _hasDeletedSpaceEntries = State(initialValue: hasDeleted)
    }

    private var archivedCount: Int {
        store.archivedHistoryCount
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            if cachedRows.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(cachedRows) { row in
                                switch row {
                                case .dayHeader(let header):
                                    HistoryDayHeaderRowView(header: header)
                                case .bundle(let bundle):
                                    HistoryTimelineBundleRowView(
                                        bundle: bundle,
                                        surface: surface,
                                        onToggleExpand: {
                                            toggleBundle(bundle.id)
                                        },
                                        onArchiveAll: {
                                            let ids = Set(bundle.entries.map(\.id))
                                            store.archiveHistoryEntries(ids)
                                            triggerArchivePulse()
                                        }
                                    )
                                    .id(row.id)
                                case .entry(let item):
                                    HistoryTimelineEntryRowView(
                                        item: item,
                                        surface: surface,
                                        isArchiveTab: activeTab == .archive,
                                        isOrganizeMode: isOrganizeMode,
                                        isSelected: selectedIDs.contains(item.id),
                                        isKeyboardHighlighted: keyboardSelectedID == item.id,
                                        contextTheme: { ThemedContextMenuTheme.from(store: store) },
                                        onOpen: { activate in
                                            openEntry(item.entry, activate: activate)
                                        },
                                        onToggleSelect: {
                                            toggleSelection(item.id)
                                        },
                                        onToggleArchive: {
                                            toggleArchive(item.entry)
                                        },
                                        onDelete: {
                                            store.deleteHistoryEntry(item.id)
                                        },
                                        onCopyURL: {
                                            copyURL(item.entry.urlString)
                                        }
                                    )
                                    .id(row.id)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 18)
                    }
                    .onChange(of: keyboardSelectedID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo("entry:\(newID.uuidString)", anchor: .center)
                            }
                        }
                    }
                }
            }

            if isOrganizeMode {
                organizeFooterBar
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: store.historyRevision) { _, _ in
            rebuildTimeline()
        }
        .onChange(of: activeTab) { _, _ in
            isOrganizeMode = false
            selectedIDs.removeAll()
            expandedBundleIDs.removeAll()
            keyboardSelectedID = nil
            rebuildTimeline()
        }
        .onChange(of: searchQuery) { _, _ in
            keyboardSelectedID = nil
            rebuildTimeline()
        }
        .onChange(of: spaceFilter) { _, _ in
            keyboardSelectedID = nil
            rebuildTimeline()
        }
        .onChange(of: isOrganizeMode) { _, active in
            if !active {
                selectedIDs.removeAll()
            }
            rebuildTimeline()
        }
        .onChange(of: store.spaces) { _, _ in
            rebuildTimeline()
        }
        .onKeyPress(.downArrow) {
            moveKeyboardSelection(offset: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveKeyboardSelection(offset: -1)
            return .handled
        }
        .onKeyPress(.return) {
            if let entry = highlightedEntry() {
                let openInBackground = NSEvent.modifierFlags.contains(.command)
                openEntry(entry, activate: !openInBackground)
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - Header (Tabs + Organize + Search + Space Filter Chips)

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 16) {
                tabButton(
                    title: "履歴",
                    tab: .history,
                    showArchiveIcon: false,
                    badgeCount: 0
                )

                tabButton(
                    title: "アーカイブ",
                    tab: .archive,
                    showArchiveIcon: archivedCount > 0,
                    badgeCount: archivedCount
                )

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isOrganizeMode.toggle()
                        if !isOrganizeMode {
                            selectedIDs.removeAll()
                        }
                    }
                } label: {
                    Text(isOrganizeMode ? "完了" : "整理")
                        .font(.system(size: 12.5, weight: isOrganizeMode ? .semibold : .medium))
                        .foregroundStyle(isOrganizeMode ? .white : .white.opacity(0.78))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isOrganizeMode ? surface.accentColor.opacity(0.28) : Color.white.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    isOrganizeMode ? surface.accentColor.opacity(0.65) : Color.white.opacity(0.08),
                                    lineWidth: 0.75
                                )
                        )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.48))

                    TextField(
                        activeTab == .history ? "履歴を検索" : "アーカイブを検索",
                        text: $searchQuery
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isSearchFocused)

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(surface.searchBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                )

                spaceFilterMenu
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func tabButton(
        title: String,
        tab: HistoryPanelSubTab,
        showArchiveIcon: Bool,
        badgeCount: Int
    ) -> some View {
        let isSelected = activeTab == tab
        let indicatorColor = (tab == .archive) ? HistoryTimelineStyle.archiveOrange : surface.accentColor

        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                activeTab = tab
            }
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    if showArchiveIcon {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                            .scaleEffect(archivePulse ? 1.24 : 1.0)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }

                    Text(title)
                        .font(.system(size: isSelected ? 17 : 14.5, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.50))

                    if showArchiveIcon && badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isSelected ? .white : HistoryTimelineStyle.archiveOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                HistoryTimelineStyle.archiveOrange.opacity(isSelected ? 0.36 : 0.18),
                                in: Capsule()
                            )
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.65), value: showArchiveIcon)
                .animation(.spring(response: 0.24, dampingFraction: 0.52), value: archivePulse)

                Capsule()
                    .fill(isSelected ? indicatorColor : .clear)
                    .frame(width: 22, height: 2.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var spaceFilterMenu: some View {
        let selectedAccent = selectedSpaceAccentColor
        let isFiltered = spaceFilter != .all

        return Menu {
            Button {
                spaceFilter = .all
            } label: {
                Label("すべてのスペース", systemImage: spaceFilter == .all ? "checkmark" : "")
            }

            Divider()

            ForEach(store.spaces) { space in
                Button {
                    spaceFilter = .space(space.id)
                } label: {
                    Label(space.name, systemImage: spaceFilter == .space(space.id) ? "checkmark" : "")
                }
            }

            if hasDeletedSpaceEntries {
                Divider()
                Button {
                    spaceFilter = .deletedSpaces
                } label: {
                    Label("削除済みスペース", systemImage: spaceFilter == .deletedSpaces ? "checkmark" : "")
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let selectedAccent {
                    Circle()
                        .fill(selectedAccent)
                        .frame(width: 6.5, height: 6.5)
                }
                Text(spaceFilterMenuTitle)
                    .font(.system(size: 12, weight: isFiltered ? .semibold : .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .opacity(0.65)
            }
            .foregroundStyle(isFiltered ? .white : .white.opacity(0.82))
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(
                isFiltered ? (selectedAccent ?? surface.accentColor).opacity(0.24) : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isFiltered ? (selectedAccent ?? surface.accentColor).opacity(0.62) : Color.white.opacity(0.10),
                        lineWidth: 0.75
                    )
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var spaceFilterMenuTitle: String {
        switch spaceFilter {
        case .all:
            return "Space: すべて"
        case .deletedSpaces:
            return "Space: 削除済み"
        case .space(let id):
            if let name = store.spaces.first(where: { $0.id == id })?.name {
                return name
            }
            return "削除済み"
        }
    }

    private var selectedSpaceAccentColor: Color? {
        switch spaceFilter {
        case .all:
            return nil
        case .deletedSpaces:
            return HistorySpaceBadge.deletedGray.color
        case .space(let id):
            if let space = store.spaces.first(where: { $0.id == id }) {
                return HistorySpaceBadge.vividAccent(for: space).color
            }
            return HistorySpaceBadge.deletedGray.color
        }
    }

    // MARK: - Empty State & Organize Footer

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: activeTab == .history ? "clock.arrow.circlepath" : "archivebox")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(
                    activeTab == .archive
                        ? HistoryTimelineStyle.archiveOrange.opacity(0.45)
                        : Color.white.opacity(0.30)
                )
            Text(emptyMessage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
            if activeTab == .archive && searchQuery.isEmpty && spaceFilter == .all {
                Text("履歴の各行にあるアーカイブボタンを押すとマークが付き、ここに一覧表示されます。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.40))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if !searchQuery.isEmpty || spaceFilter != .all {
            return activeTab == .history ? "一致する履歴がありません" : "一致するアーカイブがありません"
        }
        return activeTab == .history ? "履歴はまだありません" : "アーカイブはまだありません"
    }

    private var organizeFooterBar: some View {
        HStack(spacing: 8) {
            Text("\(selectedIDs.count)件を選択中")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.80))

            Spacer(minLength: 6)

            if activeTab == .history {
                Button("履歴をすべて消去") {
                    store.clearHistory(includeArchived: false)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button("アーカイブ") {
                    let targets = selectedIDs
                    store.archiveHistoryEntries(targets)
                    triggerArchivePulse()
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(selectedIDs.isEmpty ? 0.35 : 0.96))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    HistoryTimelineStyle.archiveOrange.opacity(selectedIDs.isEmpty ? 0.18 : 0.80),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

                Button("削除") {
                    store.deleteHistoryEntries(selectedIDs)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(selectedIDs.isEmpty ? 0.35 : 0.95))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color.red.opacity(selectedIDs.isEmpty ? 0.20 : 0.76),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            } else {
                Button("すべて解除") {
                    for entry in store.archivedHistory {
                        store.unarchiveHistoryEntry(entry.id)
                    }
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button("マーク解除") {
                    for id in selectedIDs {
                        store.unarchiveHistoryEntry(id)
                    }
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(selectedIDs.isEmpty ? 0.35 : 0.96))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    HistoryTimelineStyle.archiveOrange.opacity(selectedIDs.isEmpty ? 0.18 : 0.80),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

                Button("完全削除") {
                    store.deleteHistoryEntries(selectedIDs)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(selectedIDs.isEmpty ? 0.35 : 0.95))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color.red.opacity(selectedIDs.isEmpty ? 0.20 : 0.76),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.42))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.75)
        }
    }

    // MARK: - Actions & Index Rebuild

    private func rebuildTimeline() {
        // History tab shows all entries (with orange marks on archived items);
        // Archive tab filters down to archived entries only (#145).
        let sourceEntries = (activeTab == .history) ? store.history : store.archivedHistory
        let knownSpaceIDs = Set(store.spaces.map(\.id))
        hasDeletedSpaceEntries = sourceEntries.contains { entry in
            guard let sid = entry.spaceID else { return true }
            return !knownSpaceIDs.contains(sid)
        }
        if spaceFilter == .deletedSpaces && !hasDeletedSpaceEntries {
            spaceFilter = .all
        }

        let shouldBundle = !isOrganizeMode && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        cachedRows = HistoryTimelineBuilder.buildRows(
            entries: sourceEntries,
            spaces: store.spaces,
            query: searchQuery,
            spaceFilter: spaceFilter,
            bundleConsecutiveDomains: shouldBundle,
            expandedBundleIDs: expandedBundleIDs
        )
    }

    private func toggleBundle(_ id: String) {
        withAnimation(.easeOut(duration: 0.14)) {
            if expandedBundleIDs.contains(id) {
                expandedBundleIDs.remove(id)
            } else {
                expandedBundleIDs.insert(id)
            }
            rebuildTimeline()
        }
    }

    private func toggleArchive(_ entry: HistoryEntry) {
        let wasArchived = entry.isArchived
        store.toggleArchiveHistoryEntry(entry.id)
        if !wasArchived {
            triggerArchivePulse()
        }
    }

    private func triggerArchivePulse() {
        archivePulse = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            archivePulse = false
        }
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func openEntry(_ entry: HistoryEntry, activate: Bool) {
        guard let url = entry.url else { return }
        store.openTab(url: url, activate: activate)
        if activate {
            onClose()
        }
    }

    private func copyURL(_ urlString: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlString, forType: .string)
        store.showToast("URL をコピーしました")
    }

    private func moveKeyboardSelection(offset: Int) {
        let entryIDs: [UUID] = cachedRows.compactMap { row in
            if case .entry(let item) = row { return item.id }
            return nil
        }
        guard !entryIDs.isEmpty else { return }
        if let current = keyboardSelectedID, let idx = entryIDs.firstIndex(of: current) {
            let next = max(0, min(entryIDs.count - 1, idx + offset))
            keyboardSelectedID = entryIDs[next]
        } else {
            keyboardSelectedID = offset >= 0 ? entryIDs.first : entryIDs.last
        }
    }

    private func highlightedEntry() -> HistoryEntry? {
        guard let targetID = keyboardSelectedID else { return nil }
        for row in cachedRows {
            if case .entry(let item) = row, item.id == targetID {
                return item.entry
            }
        }
        return nil
    }
}

// MARK: - Day Header Row

private struct HistoryDayHeaderRowView: View {
    let header: HistoryTimelineDayHeader
    private let axisWidth: CGFloat = 26

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if header.passThroughConnector != .none,
                   let fromColor = header.passThroughFromColor,
                   let toColor = header.passThroughToColor {
                    HistoryTimelineSegmentLine(
                        style: header.passThroughConnector,
                        topRGBA: fromColor,
                        bottomRGBA: toColor,
                        transitionShape: fromColor == toColor ? .uniform : .sharpCenter
                    )
                    .frame(width: 2)
                }
            }
            .frame(width: axisWidth)
            .frame(maxHeight: .infinity)

            HStack(spacing: 10) {
                Text(header.title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(header.pill.foreground.color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 3.5)
                    .background(header.pill.background.color, in: Capsule())

                Rectangle()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 1)

                Text("\(header.count)件")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.50))
            }
            .padding(.top, header.passThroughConnector == .none ? 4 : 13)
            .padding(.bottom, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Google Inbox-Style Consecutive Domain Bundle Row

private struct HistoryTimelineBundleRowView: View {
    let bundle: HistoryTimelineBundleItem
    let surface: LibraryDrawerSurfacePalette
    let onToggleExpand: () -> Void
    let onArchiveAll: () -> Void

    @State private var isHovered: Bool = false

    private let axisWidth: CGFloat = 26
    private let cardCornerRadius: CGFloat = 14

    private var hasArchivedEntries: Bool {
        bundle.entries.contains(where: \.isArchived)
    }

    private var cardShape: UnevenRoundedRectangle {
        let top: CGFloat = (bundle.cardPosition == .single || bundle.cardPosition == .first) ? cardCornerRadius : 0
        let bottom: CGFloat = (bundle.cardPosition == .single || bundle.cardPosition == .last) ? cardCornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            bundleCardColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = bundle.spaceBadge.accentColor
        let dotColor = selfRGBA.color

        return GeometryReader { geo in
            let midX = geo.size.width * 0.5
            let midY = geo.size.height * 0.5

            ZStack {
                if bundle.topConnector != .none {
                    let topShape: TimelineGradientShape = (bundle.topConnector == .solid && bundle.topConnectorNeedsGradient)
                        ? .sharpFromTopEdge
                        : .uniform
                    let topEdgeColor = (topShape == .sharpFromTopEdge)
                        ? bundle.topConnectorColor.blended(with: selfRGBA, fraction: 0.5)
                        : (bundle.topConnector == .dashed ? bundle.topConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: bundle.topConnector,
                        topRGBA: topEdgeColor,
                        bottomRGBA: bundle.topConnector == .dashed ? bundle.topConnectorColor : selfRGBA,
                        transitionShape: topShape
                    )
                    .frame(width: 2, height: midY)
                    .position(x: midX, y: midY * 0.5)
                }

                if bundle.bottomConnector != .none {
                    let bottomShape: TimelineGradientShape = (bundle.bottomConnector == .solid && bundle.bottomConnectorNeedsGradient)
                        ? .sharpToBottomEdge
                        : .uniform
                    let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                        ? selfRGBA.blended(with: bundle.bottomConnectorColor, fraction: 0.5)
                        : (bundle.bottomConnector == .dashed ? bundle.bottomConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: bundle.bottomConnector,
                        topRGBA: bundle.bottomConnector == .dashed ? bundle.bottomConnectorColor : selfRGBA,
                        bottomRGBA: bottomEdgeColor,
                        transitionShape: bottomShape
                    )
                    .frame(width: 2, height: geo.size.height - midY)
                    .position(x: midX, y: midY + (geo.size.height - midY) * 0.5)
                }

                Circle()
                    .fill(surface.backgroundBottom)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .strokeBorder(dotColor.opacity(bundle.isExpanded ? 0.95 : 0.78), lineWidth: 1.6)
                    )
                    .position(x: midX, y: midY)

                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: dotColor.opacity(0.45), radius: 3)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: axisWidth)
    }

    private var bundleCardColumn: some View {
        let badge = bundle.spaceBadge
        let accent = badge.accentColor.color

        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(bundle.latestTimeLabel)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.54))
                    .frame(width: 38, alignment: .leading)

                // Stacked double-plate favicon icon (Google Inbox bundle feel)
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 26, height: 26)
                        .offset(x: 2.5, y: 2.5)

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: 27, height: 27)
                        .shadow(color: .black.opacity(0.24), radius: 2, y: 1)

                    FaviconView(
                        host: bundle.host,
                        fallbackText: bundle.displayDomain,
                        size: 16,
                        isDarkBackground: false
                    )
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(bundle.leadTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("\(bundle.displayDomain) ・ ほか\(bundle.entries.count - 1)ページ（\(bundle.timeRangeLabel)）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.54))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right-aligned stack pill + fixed-width Space slot so stack badges align vertically across rows
                HStack(spacing: 6) {
                    if hasArchivedEntries && !isHovered {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                    }

                    HStack(spacing: 3) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 9))
                        Text("\(bundle.entries.count)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        Image(systemName: bundle.isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(bundle.isExpanded ? .white : accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        (bundle.isExpanded ? accent.opacity(0.45) : accent.opacity(0.18)),
                        in: Capsule()
                    )
                    .fixedSize(horizontal: true, vertical: false)

                    if isHovered {
                        Button {
                            onArchiveAll()
                        } label: {
                            Image(systemName: "archivebox")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                                .frame(width: 26, height: 26)
                                .background(
                                    HistoryTimelineStyle.archiveOrange.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("まとめてアーカイブ")
                        .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    } else {
                        HistoryTrailingSpaceBadgeView(badge: badge)
                            .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, bundle.isExpanded ? 9 : 7)

            if !bundle.isExpanded {
                HStack(spacing: 0) {
                    Spacer(minLength: 16)
                    Capsule()
                        .fill(accent.opacity(0.28))
                        .frame(height: 2)
                    Spacer(minLength: 16)
                }
                .padding(.bottom, 3)
            }
        }
        .background(
            isHovered
                ? surface.cardHoverFill
                : (bundle.isExpanded ? accent.opacity(0.13) : surface.cardFill.opacity(1.18)),
            in: cardShape
        )
        .overlay(alignment: .leading) {
            if bundle.isExpanded {
                Rectangle()
                    .fill(accent.opacity(0.85))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if bundle.cardPosition == .middle || bundle.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.75)
                    .padding(.leading, 12)
            }
        }
        .contentShape(cardShape)
        .onTapGesture {
            onToggleExpand()
        }
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Entry Row (Row-Local Hover & Seamless Card Corners)

private struct HistoryTimelineEntryRowView: View {
    let item: HistoryTimelineEntryItem
    let surface: LibraryDrawerSurfacePalette
    let isArchiveTab: Bool
    let isOrganizeMode: Bool
    let isSelected: Bool
    let isKeyboardHighlighted: Bool
    let contextTheme: @MainActor () -> ThemedContextMenuTheme
    let onOpen: (Bool) -> Void
    let onToggleSelect: () -> Void
    let onToggleArchive: () -> Void
    let onDelete: () -> Void
    let onCopyURL: () -> Void

    @State private var isHovered: Bool = false

    private let axisWidth: CGFloat = 26
    private let cardCornerRadius: CGFloat = 14

    private var isBundledChild: Bool {
        item.bundleID != nil
    }

    private var cardShape: UnevenRoundedRectangle {
        let top: CGFloat = (item.cardPosition == .single || item.cardPosition == .first) ? cardCornerRadius : 0
        let bottom: CGFloat = (item.cardPosition == .single || item.cardPosition == .last) ? cardCornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    private var rowBackground: Color {
        if isSelected {
            return surface.cardSelectedFill
        }
        if isKeyboardHighlighted {
            return surface.accentColor.opacity(0.18)
        }
        if isHovered {
            return surface.cardHoverFill
        }
        if isBundledChild {
            return Color.black.opacity(0.16)
        }
        return surface.cardFill
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            cardContentColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = item.spaceBadge.accentColor
        let dotColor = selfRGBA.color

        return GeometryReader { geo in
            let midX = geo.size.width * 0.5
            let midY = geo.size.height * 0.5

            ZStack {
                if item.topConnector != .none {
                    let topShape: TimelineGradientShape = (item.topConnector == .solid && item.topConnectorNeedsGradient)
                        ? .sharpFromTopEdge
                        : .uniform
                    let topEdgeColor = (topShape == .sharpFromTopEdge)
                        ? item.topConnectorColor.blended(with: selfRGBA, fraction: 0.5)
                        : (item.topConnector == .dashed ? item.topConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: item.topConnector,
                        topRGBA: topEdgeColor,
                        bottomRGBA: item.topConnector == .dashed ? item.topConnectorColor : selfRGBA,
                        transitionShape: topShape
                    )
                    .frame(width: 2, height: midY)
                    .position(x: midX, y: midY * 0.5)
                }

                if item.bottomConnector != .none {
                    let bottomShape: TimelineGradientShape = (item.bottomConnector == .solid && item.bottomConnectorNeedsGradient)
                        ? .sharpToBottomEdge
                        : .uniform
                    let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                        ? selfRGBA.blended(with: item.bottomConnectorColor, fraction: 0.5)
                        : (item.bottomConnector == .dashed ? item.bottomConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: item.bottomConnector,
                        topRGBA: item.bottomConnector == .dashed ? item.bottomConnectorColor : selfRGBA,
                        bottomRGBA: bottomEdgeColor,
                        transitionShape: bottomShape
                    )
                    .frame(width: 2, height: geo.size.height - midY)
                    .position(x: midX, y: midY + (geo.size.height - midY) * 0.5)
                }

                Circle()
                    .fill(dotColor.opacity(isBundledChild ? 0.72 : 1.0))
                    .frame(width: isBundledChild ? 6 : 9.5, height: isBundledChild ? 6 : 9.5)
                    .shadow(color: dotColor.opacity(item.spaceBadge.isDeletedSpace ? 0.15 : 0.42), radius: isBundledChild ? 2 : 4)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: axisWidth)
    }

    private var cardContentColumn: some View {
        HStack(spacing: 9) {
            if isOrganizeMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? surface.accentColor : .white.opacity(0.38))
            }

            Text(item.timeLabel)
                .font(.system(size: isBundledChild ? 11.5 : 12, weight: .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(0.50))
                .frame(width: 38, alignment: .leading)

            ZStack {
                RoundedRectangle(cornerRadius: isBundledChild ? 6.5 : 8, style: .continuous)
                    .fill(Color.white.opacity(0.95))
                    .frame(width: isBundledChild ? 22 : 28, height: isBundledChild ? 22 : 28)
                    .shadow(color: .black.opacity(0.20), radius: 1.5, y: 1)

                FaviconView(
                    host: item.host,
                    fallbackText: item.displayTitle,
                    size: isBundledChild ? 14 : 17,
                    isDarkBackground: false
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .font(.system(size: isBundledChild ? 12.5 : 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.93))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(isHovered || isBundledChild ? item.displayPath : item.displayDomain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isHovered ? Color.white.opacity(0.68) : Color.white.opacity(0.46))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isOrganizeMode && isHovered {
                hoverActionButtons
            } else {
                HStack(spacing: 6) {
                    if item.entry.isArchived {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                            .help("アーカイブ済み")
                    }

                    if !isBundledChild {
                        HistoryTrailingSpaceBadgeView(badge: item.spaceBadge)
                            .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.leading, isBundledChild ? 18 : 12)
        .padding(.trailing, 12)
        .padding(.vertical, isBundledChild ? 8 : 10)
        .background(rowBackground, in: cardShape)
        .overlay(alignment: .leading) {
            if isBundledChild {
                Rectangle()
                    .fill(item.spaceBadge.accentColor.color.opacity(0.70))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if item.cardPosition == .middle || item.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 0.75)
                    .padding(.leading, isBundledChild ? 18 : 12)
            }
        }
        .overlay {
            if isKeyboardHighlighted {
                cardShape
                    .strokeBorder(surface.accentColor.opacity(0.65), lineWidth: 1)
            }
        }
        .contentShape(cardShape)
        .onTapGesture {
            if isOrganizeMode {
                onToggleSelect()
            } else {
                let openInBackground = NSEvent.modifierFlags.contains(.command)
                onOpen(!openInBackground)
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .themedContextMenu(
            theme: contextTheme,
            entries: {
                var entries: [ThemedContextMenuEntry] = [
                    .item("新しいタブで開く", systemImage: "plus.rectangle") {
                        onOpen(true)
                    },
                    .item("バックグラウンドで開く", systemImage: "rectangle.stack") {
                        onOpen(false)
                    },
                    .item("URL をコピー", systemImage: "link") {
                        onCopyURL()
                    },
                    .divider
                ]
                if item.entry.isArchived {
                    entries.append(.item("アーカイブを解除", systemImage: "archivebox") {
                        onToggleArchive()
                    })
                } else {
                    entries.append(.item("アーカイブに追加", systemImage: "archivebox.fill") {
                        onToggleArchive()
                    })
                }
                entries.append(.item("履歴から削除", systemImage: "trash", isDestructive: true) {
                    onDelete()
                })
                return entries
            }
        )
    }

    private var hoverActionButtons: some View {
        HStack(spacing: 6) {
            Button {
                onCopyURL()
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("URL をコピー")

            Button {
                onToggleArchive()
            } label: {
                Image(systemName: item.entry.isArchived ? "archivebox.fill" : "archivebox")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                    .frame(width: 26, height: 26)
                    .background(
                        HistoryTimelineStyle.archiveOrange.opacity(item.entry.isArchived ? 0.28 : 0.16),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(item.entry.isArchived ? "アーカイブを解除" : "アーカイブに追加")

            if isArchiveTab {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(red: 1.0, green: 0.54, blue: 0.54))
                        .frame(width: 26, height: 26)
                        .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("履歴から完全に削除")
            }
        }
    }
}

private struct HistoryTrailingSpaceBadgeView: View {
    let badge: HistorySpaceBadge

    var body: some View {
        if !badge.name.isEmpty {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(badge.accentColor.color)
                    .frame(width: 5.5, height: 5.5)
                Text(badge.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(
                badge.isDeletedSpace
                    ? Color.white.opacity(0.55)
                    : badge.accentColor.color.opacity(0.96)
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                badge.accentColor.color.opacity(badge.isDeletedSpace ? 0.14 : 0.15),
                in: Capsule()
            )
        }
    }
}

// MARK: - Vertical Timeline Connector Segment (Solid / Sharp-Edge Gradient / Dashed >= 10m)

internal enum TimelineGradientShape {
    case uniform
    /// Holds `topRGBA` until near the bottom tip (0.66), then transitions sharply to `bottomRGBA`.
    case sharpToBottomEdge
    /// Transitions sharply from `topRGBA` at the top tip (0.0 -> 0.34), then holds `bottomRGBA`.
    case sharpFromTopEdge
    /// Holds `topRGBA` -> sharp transition around center (0.34 -> 0.66) -> holds `bottomRGBA`.
    case sharpCenter
}

internal struct HistoryTimelineSegmentLine: View {
    let style: HistoryTimelineConnectorStyle
    let topRGBA: RGBAColor
    let bottomRGBA: RGBAColor
    let transitionShape: TimelineGradientShape

    var body: some View {
        Canvas { context, size in
            guard style != .none else { return }
            var path = Path()
            let x = size.width * 0.5
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))

            let opacity: Double = (style == .dashed) ? 0.55 : 0.84
            let topColor = topRGBA.color.opacity(opacity)
            let bottomColor = bottomRGBA.color.opacity(opacity)

            let strokeStyle: StrokeStyle
            switch style {
            case .solid:
                strokeStyle = StrokeStyle(lineWidth: 1.7, lineCap: .butt)
            case .dashed:
                strokeStyle = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3.5, 4.0])
            case .none:
                return
            }

            let shading: GraphicsContext.Shading
            if style == .dashed || transitionShape == .uniform || topRGBA == bottomRGBA {
                shading = .color(topColor)
            } else {
                let stops: [Gradient.Stop]
                switch transitionShape {
                case .sharpToBottomEdge:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: topColor, location: 0.66),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .sharpFromTopEdge:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: bottomColor, location: 0.34),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .sharpCenter:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: topColor, location: 0.34),
                        .init(color: bottomColor, location: 0.66),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .uniform:
                    stops = [.init(color: topColor, location: 0.0), .init(color: bottomColor, location: 1.0)]
                }

                shading = .linearGradient(
                    Gradient(stops: stops),
                    startPoint: CGPoint(x: x, y: 0),
                    endPoint: CGPoint(x: x, y: size.height)
                )
            }

            context.stroke(path, with: shading, style: strokeStyle)
        }
        .allowsHitTesting(false)
    }
}
