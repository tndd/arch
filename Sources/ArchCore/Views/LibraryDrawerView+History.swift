import AppKit
import SwiftUI

internal enum HistoryPanelSubTab: Hashable {
    case history
    case archive
}

/// Shared visual constants for the History & Archive timeline (#145).
enum HistoryTimelineStyle {
    /// Dedicated warm orange accent for archive icons, marks, badges, and actions.
    static let archiveOrange = Color(.sRGB, red: 1.0, green: 0.62, blue: 0.16)
    /// Fixed width slot for the trailing Space badge so stack badges and marks align vertically
    /// even when Space names have different lengths.
    static let spaceBadgeSlotWidth: CGFloat = 80
    /// 初期表示のスライス件数（Cmd+Y 初回マウント時の ForEach グラフ構築を最小化、#157）。
    static let initialVisibleRowLimit: Int = 48
    static let visibleRowBatchIncrement: Int = 80
}

/// ホバー中の履歴行を `@Observable` を介さず記録し、スクロールコンテナ単一の
/// `.themedContextMenu` から参照する軽量ボックス（親ビュー再評価＆行ごとの NSView 生成をゼロ化、#157）。
@MainActor
internal final class HoveredHistoryEntryBox {
    var item: HistoryTimelineEntryItem?
}

internal struct HistoryTimelinePanelView: View {
    @Bindable var store: BrowserStore
    let surface: LibraryDrawerSurfacePalette
    let preparingHistory: Bool
    @Binding var isOrganizeMode: Bool
    @Binding var keyboardSelectedID: String?
    let onClose: () -> Void

    @State var activeTab: HistoryPanelSubTab = .history
    @State var searchQuery: String = ""
    @State var spaceFilter: HistorySpaceFilter = .all
    @State var selectedIDs: Set<UUID> = []
    @State var expandedBundleIDs: Set<String> = []
    @State var timeline: HistoryPanelState
    @State private var visibleRowLimit: Int = HistoryTimelineStyle.initialVisibleRowLimit
    @State private var hoveredEntryBox = HoveredHistoryEntryBox()
    @Namespace var selectionPill
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var archivePulse: Bool = false
    @FocusState var isSearchFocused: Bool

    init(
        store: BrowserStore,
        surface: LibraryDrawerSurfacePalette,
        preparingHistory: Bool,
        isOrganizeMode: Binding<Bool>,
        keyboardSelectedID: Binding<String?>,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.surface = surface
        self.preparingHistory = preparingHistory
        _isOrganizeMode = isOrganizeMode
        _keyboardSelectedID = keyboardSelectedID
        self.onClose = onClose
        // フレーム1から空画面なしで即描画するため、BrowserStore のメモ化キャッシュから同期初期化 (#157)
        let cached = store.cachedHistoryTimeline(for: .history)
        var initialState = HistoryPanelState(cached: cached)
        let initialQuery = store.pendingHistorySearchQuery ?? ""
        if !initialQuery.isEmpty {
            initialState.update(query: initialQuery, filter: .all, organize: false, expanded: [])
        }
        _searchQuery = State(initialValue: initialQuery)
        _timeline = State(initialValue: initialState)
    }

    private var displayedRows: ArraySlice<HistoryTimelineRow> {
        let rows = timeline.result.rows
        // 画面外では先頭のみを準備し、表示開始時に通常の範囲を同期的に復元する。
        return rows.prefix(preparingHistory ? 2 : visibleRowLimit)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            if timeline.result.rows.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        let slice = displayedRows
                        let totalCount = timeline.result.rows.count
                        let prefetchTriggerID: String? = (visibleRowLimit < totalCount && !slice.isEmpty)
                            ? slice[slice.index(slice.startIndex, offsetBy: max(0, slice.count - 25))].id
                            : nil
                        let tailTriggerID: String? = (visibleRowLimit < totalCount) ? slice.last?.id : nil

                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(slice) { row in
                                rowView(for: row)
                                    .onAppear {
                                        if !preparingHistory && (row.id == prefetchTriggerID || row.id == tailTriggerID) && visibleRowLimit < totalCount {
                                            visibleRowLimit = min(totalCount, visibleRowLimit + HistoryTimelineStyle.visibleRowBatchIncrement)
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 18)
                    }
                    // 行ごとの NSViewRepresentable を廃止し、コンテナ単一の右クリックメニューへ集約 (#157)
                    .themedContextMenu(
                        theme: { ThemedContextMenuTheme.from(store: store) },
                        entries: { contextMenuEntriesForHoveredRow() }
                    )
                    .onChange(of: keyboardSelectedID) { _, newID in
                        guard let newID else { return }
                        if let targetIndex = timeline.rowIndex(for: newID), targetIndex >= visibleRowLimit {
                            visibleRowLimit = min(timeline.result.rows.count, targetIndex + 40)
                        }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }

            if isOrganizeMode {
                organizeFooterBar
            }
        }
        .onAppear {
            if let pending = store.pendingHistorySearchQuery {
                store.pendingHistorySearchQuery = nil
                if searchQuery != pending {
                    searchQuery = pending
                }
            }
        }
        // 開き直しやスワイプ中断で前回のフォーカス処理が残らないよう表示状態に紐づける。
        .task(id: store.isHistoryDrawerPresented) {
            guard store.isHistoryDrawerPresented else { return }
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            guard !Task.isCancelled, store.activeLibrarySection == .history else { return }
            isSearchFocused = true
        }
        .onChange(of: store.pendingHistorySearchQuery) { _, pending in
            guard let pending else { return }
            store.pendingHistorySearchQuery = nil
            activeTab = .history
            searchQuery = pending
        }
        .onChange(of: HistorySourceKey(revision: store.historyRevision, tab: activeTab, spacesRevision: store.spacesThemeRevision)) { old, new in
            if old.tab != new.tab {
                isOrganizeMode = false
                selectedIDs.removeAll()
                expandedBundleIDs.removeAll()
                keyboardSelectedID = nil
                hoveredEntryBox.item = nil
                visibleRowLimit = HistoryTimelineStyle.initialVisibleRowLimit
            }
            let cached = store.cachedHistoryTimeline(for: activeTab)
            let isDefaultFilter = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && spaceFilter == .all
                && !isOrganizeMode
                && expandedBundleIDs.isEmpty
            timeline.apply(cached: cached)
            if !isDefaultFilter {
                let normalized = timeline.index?.normalized(spaceFilter) ?? .all
                if normalized != spaceFilter {
                    spaceFilter = normalized
                    selectedIDs.removeAll()
                }
                rebuildTimeline()
            }
        }
        .onChange(of: searchQuery) { _, _ in resetSelection() }
        .onChange(of: spaceFilter) { _, _ in resetSelection() }
        .onChange(of: isOrganizeMode) { _, _ in resetSelection() }
        .onKeyPress(.downArrow) {
            moveKeyboardSelection(offset: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveKeyboardSelection(offset: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) { changeBundle(expand: true) }
        .onKeyPress(.leftArrow) { changeBundle(expand: false) }
        .onKeyPress(.return) {
            switch timeline.row(keyboardSelectedID) {
            case .bundle(let bundle):
                toggleBundle(bundle.id)
            case .entry(let item):
                if isOrganizeMode { toggleSelection(item.id) }
                else { openEntry(item.entry, activate: !NSEvent.modifierFlags.contains(.command)) }
            default: return .ignored
            }
            return .handled
        }
    }

    @ViewBuilder
    private func rowView(for row: HistoryTimelineRow) -> some View {
        switch row {
        case .dayHeader(let header):
            HistoryDayHeaderRowView(header: header)
        case .bundle(let bundle):
            HistoryTimelineBundleRowView(
                bundle: bundle,
                isKeyboardHighlighted: keyboardSelectedID == row.id,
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
                isKeyboardHighlighted: keyboardSelectedID == row.id,
                onHoverChange: { hovering in
                    if hovering {
                        hoveredEntryBox.item = item
                    } else if hoveredEntryBox.item?.id == item.id {
                        hoveredEntryBox.item = nil
                    }
                },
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

    private func contextMenuEntriesForHoveredRow() -> [ThemedContextMenuEntry] {
        guard let item = hoveredEntryBox.item else { return [] }
        var entries: [ThemedContextMenuEntry] = [
            .item("新しいタブで開く", systemImage: "plus.rectangle") {
                openEntry(item.entry, activate: true)
            },
            .item("バックグラウンドで開く", systemImage: "rectangle.stack") {
                openEntry(item.entry, activate: false)
            },
            .item("URL をコピー", systemImage: "link") {
                copyURL(item.entry.urlString)
            },
            .divider
        ]
        if item.entry.isArchived {
            entries.append(.item("アーカイブを解除", systemImage: "archivebox") {
                toggleArchive(item.entry)
            })
        } else {
            entries.append(.item("アーカイブに追加", systemImage: "archivebox.fill") {
                toggleArchive(item.entry)
            })
        }
        entries.append(.item("履歴から削除", systemImage: "trash", isDestructive: true) {
            store.deleteHistoryEntry(item.id)
        })
        return entries
    }

    private func resetSelection() {
        selectedIDs.removeAll()
        keyboardSelectedID = nil
        hoveredEntryBox.item = nil
        visibleRowLimit = HistoryTimelineStyle.initialVisibleRowLimit
        rebuildTimeline()
    }

    private func rebuildTimeline() {
        timeline.update(query: searchQuery, filter: spaceFilter, organize: isOrganizeMode, expanded: expandedBundleIDs)
        selectedIDs = timeline.result.visibleSelection(selectedIDs)
        if timeline.row(keyboardSelectedID) == nil { keyboardSelectedID = nil }
    }

    private func changeBundle(expand: Bool) -> KeyPress.Result {
        switch timeline.row(keyboardSelectedID) {
        case .bundle(let bundle):
            if expand != bundle.isExpanded { toggleBundle(bundle.id) }
        case .entry(let item) where !expand:
            guard let parent = item.bundleID else { return .ignored }
            keyboardSelectedID = parent
            toggleBundle(parent)
        default: return .ignored
        }
        return .handled
    }

    private func toggleBundle(_ id: String) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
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

    func triggerArchivePulse() {
        guard !reduceMotion else { return }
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
        keyboardSelectedID = timeline.next(after: keyboardSelectedID, offset: offset)
    }
}
