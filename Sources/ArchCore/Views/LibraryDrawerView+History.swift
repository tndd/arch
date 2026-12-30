import AppKit
import SwiftUI

internal enum HistoryPanelSubTab: Equatable {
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
}

internal struct HistoryTimelinePanelView: View {
    @Bindable var store: BrowserStore
    let surface: LibraryDrawerSurfacePalette
    @Binding var isOrganizeMode: Bool
    @Binding var keyboardSelectedID: String?
    let onClose: () -> Void

    @State var activeTab: HistoryPanelSubTab = .history
    @State var searchQuery: String = ""
    @State var spaceFilter: HistorySpaceFilter = .all
    @State var selectedIDs: Set<UUID> = []
    @State var expandedBundleIDs: Set<String> = []
    @State var timeline = HistoryPanelState()
    @Namespace var selectionPill
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var archivePulse: Bool = false
    @FocusState var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            if timeline.result.rows.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(timeline.result.rows) { row in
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
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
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
        .onChange(of: HistorySourceKey(revision: store.historyRevision, tab: activeTab, spaces: store.spaces),
                  initial: true) { old, new in
            if old.tab != new.tab {
                isOrganizeMode = false
                selectedIDs.removeAll()
                expandedBundleIDs.removeAll()
                keyboardSelectedID = nil
            }
            timeline.reload(entries: activeTab == .history ? store.history : store.archivedHistory, spaces: store.spaces)
            let normalized = timeline.index?.normalized(spaceFilter) ?? .all
            if normalized != spaceFilter {
                spaceFilter = normalized
                selectedIDs.removeAll()
            }
            rebuildTimeline()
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

    private func resetSelection() {
        selectedIDs.removeAll()
        keyboardSelectedID = nil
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
