import AppKit
import SwiftUI

extension LibraryDrawerView {
    // MARK: - History Panel (Matches Arc History Screenshot)

    private var filteredHistoryEntries: [HistoryEntry] {
        let calendar = Calendar.current
        let q = historySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return store.history.filter { entry in
            switch historyFilter {
            case .all:
                break
            case .today:
                guard calendar.isDateInToday(entry.visitedAt) else { return false }
            case .yesterday:
                guard calendar.isDateInYesterday(entry.visitedAt) else { return false }
            case .earlier:
                guard !calendar.isDateInToday(entry.visitedAt) && !calendar.isDateInYesterday(entry.visitedAt) else {
                    return false
                }
            }

            if q.isEmpty { return true }
            return entry.displayTitle.lowercased().contains(q)
                || entry.urlString.lowercased().contains(q)
        }
    }

    private var groupedHistory: [(title: String, items: [HistoryEntry])] {
        let calendar = Calendar.current
        var today: [HistoryEntry] = []
        var yesterday: [HistoryEntry] = []
        var earlier: [HistoryEntry] = []

        for item in filteredHistoryEntries {
            if calendar.isDateInToday(item.visitedAt) {
                today.append(item)
            } else if calendar.isDateInYesterday(item.visitedAt) {
                yesterday.append(item)
            } else {
                earlier.append(item)
            }
        }

        var groups: [(String, [HistoryEntry])] = []
        if !today.isEmpty { groups.append(("今日", today)) }
        if !yesterday.isEmpty { groups.append(("昨日", yesterday)) }
        if !earlier.isEmpty { groups.append(("以前", earlier)) }
        return groups
    }

    internal var historyLibraryPanel: some View {
        VStack(spacing: 0) {
            // Top search + filter bar
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.45))

                    TextField("履歴を検索...", text: $historySearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($isHistorySearchFocused)

                    if !historySearchQuery.isEmpty {
                        Button {
                            historySearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                Menu {
                    ForEach(HistoryDateFilter.allCases) { f in
                        Button {
                            historyFilter = f
                        } label: {
                            Label(f.rawValue, systemImage: historyFilter == f ? "checkmark" : "")
                        }
                    }
                    if !store.history.isEmpty {
                        Divider()
                        Button("履歴をすべて消去", role: .destructive) {
                            store.clearHistory()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 12))
                        Text(historyFilter == .all ? "フィルタ" : historyFilter.rawValue)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if groupedHistory.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "clock")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(historySearchQuery.isEmpty ? "履歴はまだありません" : "一致する履歴がありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(groupedHistory, id: \.title) { group in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .padding(.horizontal, 16)
                                    .padding(.top, 4)
                                    .padding(.bottom, 2)

                                ForEach(group.items) { entry in
                                    historyEntryRow(entry)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 14)
                }
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                isHistorySearchFocused = true
            }
        }
    }

    private func historyEntryRow(_ entry: HistoryEntry) -> some View {
        let isHovered = hoveredHistoryID == entry.id

        return HStack(spacing: 11) {
            FaviconView(
                host: URLResolver.host(for: entry.url),
                fallbackText: entry.displayTitle,
                size: 16,
                isDarkBackground: true
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isHovered {
                    Text(entry.visitedAt, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.52))
                } else {
                    Text(entry.urlString.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 6)

            if isHovered {
                HStack(spacing: 10) {
                    Button {
                        store.deleteHistoryEntry(entry.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("履歴から削除")

                    Button {
                        if let url = entry.url {
                            store.openTab(url: url, activate: true)
                            closeDrawer()
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.left")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("このページを開く")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isHovered ? Color.white.opacity(0.10) : .clear)
        )
        .padding(.horizontal, 8)
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onTapGesture {
            if let url = entry.url {
                store.openTab(url: url, activate: true)
                closeDrawer()
            }
        }
        .onHover { hovering in
            hoveredHistoryID = hovering ? entry.id : (hoveredHistoryID == entry.id ? nil : hoveredHistoryID)
        }
        .themedContextMenu(
            theme: { ThemedContextMenuTheme.from(store: store) },
            entries: {
                [
                    .item("新しいタブで開く", systemImage: "plus.rectangle") {
                        if let url = entry.url {
                            store.openTab(url: url, activate: true)
                            closeDrawer()
                        }
                    },
                    .item("URL をコピー", systemImage: "link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.urlString, forType: .string)
                        store.showToast("Copied URL")
                    },
                    .divider,
                    .item("履歴から削除", systemImage: "trash", isDestructive: true) {
                        store.deleteHistoryEntry(entry.id)
                    }
                ]
            }
        )
    }

}
