import AppKit
import SwiftUI

public struct LibraryDrawerView: View {
    @Bindable public var store: BrowserStore
    @State private var historySearchQuery: String = ""
    @State private var historyFilter: HistoryDateFilter = .all
    @State private var hoveredHistoryID: UUID?
    @State private var showArchivedSpaces: Bool = false
    @State private var activityDayStamps: [String] = []
    @State private var selectedActivityDay: String?
    @State private var activityEvents: [BehaviorLogEvent] = []
    @FocusState private var isHistorySearchFocused: Bool

    private enum HistoryDateFilter: String, CaseIterable, Identifiable {
        case all = "すべて"
        case today = "今日"
        case yesterday = "昨日"
        case earlier = "以前"
        var id: String { rawValue }
    }

    public init(store: BrowserStore) {
        self.store = store
    }

    private var drawerWidth: CGFloat {
        // Activity gets the wide (Spaces-class) width so a full day of events
        // can be scanned by time without wrapping every row.
        store.activeLibrarySection == .history ? 460 : 760
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftNavRail

            Divider()
                .opacity(0.25)

            Group {
                switch store.activeLibrarySection {
                case .spaces:
                    spacesLibraryPanel
                case .history:
                    historyLibraryPanel
                case .activity:
                    activityLibraryPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: drawerWidth)
        .background(Color(.sRGB, red: 0.13, green: 0.13, blue: 0.15, opacity: 0.98))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.white.opacity(0.10))
                .frame(width: 1)
        }
        .shadow(color: .black.opacity(0.42), radius: 26, x: 8)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: store.activeLibrarySection)
        .onKeyPress(.escape) {
            closeDrawer()
            return .handled
        }
    }

    // MARK: - Left Navigation Rail (Matches Arc Library Screenshot)

    private var leftNavRail: some View {
        VStack(spacing: 10) {
            Spacer()
                .frame(height: 44)

            railButton(
                section: .spaces,
                icon: "rectangle.on.rectangle",
                label: "スペース"
            )

            railButton(
                section: .history,
                icon: "archivebox",
                label: "履歴"
            )

            railButton(
                section: .activity,
                icon: "waveform.path.ecg",
                label: "アクティビティ"
            )

            Spacer()

            HStack(spacing: 8) {
                Button {
                    closeDrawer()
                } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("閉じる (Esc)")
            }
            .padding(.bottom, 12)
        }
        .frame(width: 82)
        .background(Color(.sRGB, red: 0.17, green: 0.17, blue: 0.19, opacity: 0.98))
    }

    private func railButton(section: LibrarySection, icon: String, label: String) -> some View {
        let isSelected = store.activeLibrarySection == section

        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                store.activeLibrarySection = section
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(isSelected ? Color(red: 0.56, green: 0.72, blue: 1.0) : Color(red: 0.50, green: 0.65, blue: 0.90).opacity(0.85))
                Text(label)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
            }
            .frame(width: 66, height: 64)
            .background(
                isSelected ? Color.white.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 11)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Spaces Management Panel (Active Spaces + Archived Spaces)

    private var spacesLibraryPanel: some View {
        let activeList = store.activeSpaces
        let archivedList = store.archivedSpaces
        let displayedSpaces = showArchivedSpaces ? archivedList : activeList

        return VStack(alignment: .leading, spacing: 0) {
            // Top bar with Active / Archived switcher
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    spaceSegmentButton(
                        title: "アクティブ (\(activeList.count))",
                        isSelected: !showArchivedSpaces
                    ) {
                        showArchivedSpaces = false
                    }

                    spaceSegmentButton(
                        title: "アーカイブ済み (\(archivedList.count))",
                        isSelected: showArchivedSpaces
                    ) {
                        showArchivedSpaces = true
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 14)

            if displayedSpaces.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: showArchivedSpaces ? "archivebox" : "rectangle.on.rectangle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(showArchivedSpaces ? "アーカイブ済みのスペースはありません" : "スペースがありません")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                    if showArchivedSpaces {
                        Text("スペースカードの「•••」メニューからスペースをアーカイブして保管できます。")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .center, spacing: 18) {
                        ForEach(displayedSpaces) { space in
                            spaceOverviewCard(space)
                        }

                        if !showArchivedSpaces {
                            // Arc-style round blue "+" button to create a new Space
                            Button {
                                store.editingSpaceID = nil
                                store.isSpaceEditorPresented = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(Color(red: 0.27, green: 0.42, blue: 0.64), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("新しいスペースを作成 (⌘⇧N)")
                            .padding(.trailing, 18)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 22)
                }
            }
        }
    }

    private func spaceSegmentButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func spaceOverviewCard(_ space: Space) -> some View {
        let isActiveSpace = !space.isArchived && store.activeSpaceID == space.id
        let activeIDs = store.activeSpaces.map(\.id)
        let activePos = activeIDs.firstIndex(of: space.id)

        return VStack(alignment: .leading, spacing: 0) {
            // Card Header
            HStack(spacing: 8) {
                Image(systemName: space.iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))

                Text(space.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)

                if space.isArchived {
                    Text("Archived")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }

                Spacer()

                Button {
                    store.editingSpaceID = space.id
                    store.isSpaceEditorPresented = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("スペースを編集")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                if !space.isArchived {
                    store.selectSpace(space.id)
                    closeDrawer()
                }
            }

            // Card Content: Favorites, Pinned, Folders, Divider, Today
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    if !space.favoriteTabs.isEmpty {
                        ForEach(space.favoriteTabs) { tab in
                            spaceCardTabRow(tab: tab, space: space, indent: 0)
                        }
                    }

                    ForEach(space.topLevelPinnedTabs) { tab in
                        spaceCardTabRow(tab: tab, space: space, indent: 0)
                    }

                    ForEach(space.childFolders(of: nil)) { folder in
                        SpaceCardFolderTreeView(
                            store: store,
                            folder: folder,
                            space: space,
                            depth: 0,
                            onSelectTab: { selectedTab in
                                if space.isArchived {
                                    store.unarchiveSpace(space.id, activate: true)
                                }
                                store.selectTab(selectedTab.id, inSpaceID: space.id)
                                closeDrawer()
                            }
                        )
                    }

                    if !space.todayTabs.isEmpty {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: 1)
                            .padding(.vertical, 6)

                        ForEach(space.todayTabs) { tab in
                            spaceCardTabRow(tab: tab, space: space, indent: 0)
                        }
                    }

                    if space.tabs.isEmpty && space.folders.isEmpty {
                        Text("タブがありません")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.4))
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }

            // Card Footer
            HStack(spacing: 8) {
                if space.isArchived {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.unarchiveSpace(space.id, activate: true)
                            showArchivedSpaces = false
                        }
                    } label: {
                        Label("復元する", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button(role: .destructive) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.deleteSpace(space.id)
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("完全に削除")
                } else {
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.moveSpace(space.id, offset: -1)
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity((activePos ?? 0) > 0 ? 0.65 : 0.22))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .disabled((activePos ?? 0) == 0)
                        .help("左へ移動")

                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.moveSpace(space.id, offset: 1)
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity((activePos ?? 0) < activeIDs.count - 1 ? 0.65 : 0.22))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .disabled((activePos ?? 0) >= activeIDs.count - 1)
                        .help("右へ移動")
                    }

                    Spacer()

                    Menu {
                        Button("スペースを開く") {
                            store.selectSpace(space.id)
                            closeDrawer()
                        }
                        Button("スペースを編集…") {
                            store.editingSpaceID = space.id
                            store.isSpaceEditorPresented = true
                        }
                        if store.activeSpaces.count > 1 {
                            Divider()
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    store.archiveSpace(space.id)
                                }
                            } label: {
                                Label("スペースをアーカイブ", systemImage: "archivebox")
                            }
                            Button("スペースを削除", role: .destructive) {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    store.deleteSpace(space.id)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 26, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.14))
        }
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: space.isArchived
                    ? [Color(.sRGB, red: 0.20, green: 0.20, blue: 0.22, opacity: 0.92), Color(.sRGB, red: 0.16, green: 0.16, blue: 0.18, opacity: 0.92)]
                    : [space.primaryColor.color.opacity(0.88), space.secondaryColor.color.opacity(0.82)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isActiveSpace ? Color.white.opacity(0.28) : Color.white.opacity(0.08), lineWidth: isActiveSpace ? 1.5 : 1)
        )
    }

    private func spaceCardTabRow(tab: BrowserTab, space: Space, indent: Int) -> some View {
        HStack(spacing: 9) {
            FaviconView(
                host: URLResolver.host(for: tab.url),
                iconURL: tab.faviconURL,
                fallbackText: tab.displayTitle,
                size: 15,
                isDarkBackground: true
            )
            Text(tab.displayTitle)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(6 + indent * 14))
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            if space.isArchived {
                store.unarchiveSpace(space.id, activate: true)
            }
            store.selectTab(tab.id, inSpaceID: space.id)
            closeDrawer()
        }
    }

    // MARK: - Activity Panel (Behavior Log Viewer)

    private static let activityISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let activityDayStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func reloadActivity(selectLatestDay: Bool = false) {
        activityDayStamps = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
        let selectionIsValid = selectedActivityDay.map { activityDayStamps.contains($0) } ?? false
        if selectLatestDay || !selectionIsValid {
            selectedActivityDay = activityDayStamps.first
        }
        if let day = selectedActivityDay {
            activityEvents = BehaviorLogReader.events(in: store.behaviorLogDirectory, dayStamp: day)
        } else {
            activityEvents = []
        }
    }

    private func activityDayLabel(_ dayStamp: String) -> String {
        let today = Self.activityDayStampFormatter.string(from: Date())
        let yesterday = Self.activityDayStampFormatter.string(from: Date().addingTimeInterval(-86_400))
        if dayStamp == today { return "\(dayStamp)（今日）" }
        if dayStamp == yesterday { return "\(dayStamp)（昨日）" }
        return dayStamp
    }

    private var activityLibraryPanel: some View {
        VStack(spacing: 0) {
            // Top bar: day picker + refresh
            HStack(spacing: 8) {
                Menu {
                    ForEach(activityDayStamps, id: \.self) { day in
                        Button {
                            selectedActivityDay = day
                        } label: {
                            Label(activityDayLabel(day), systemImage: selectedActivityDay == day ? "checkmark" : "")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12))
                        Text(selectedActivityDay.map(activityDayLabel) ?? "日付")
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
                .disabled(activityDayStamps.isEmpty)

                Spacer()

                if !activityEvents.isEmpty {
                    Text("\(activityEvents.count) 件")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                }

                Button {
                    reloadActivity()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .help("再読み込み")
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if activityDayStamps.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text("アクティビティはまだありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Text("設定の Power タブで行動ログが有効な間、タブやアプリの行動がここに記録されます。")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if activityEvents.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text("この日の記録はありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(activityEvents.enumerated()), id: \.offset) { _, event in
                            activityEventRow(event)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 14)
                }
            }
        }
        .onAppear {
            reloadActivity(selectLatestDay: true)
        }
        .onChange(of: selectedActivityDay) { _, _ in
            reloadActivity()
        }
    }

    private func activityEventRow(_ event: BehaviorLogEvent) -> some View {
        let timeText: String = {
            guard let date = Self.activityISOFormatter.date(from: event.ts) else { return event.ts }
            return date.formatted(.dateTime.hour().minute().second())
        }()
        let summary = [event.title, event.url, event.detail]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? ""
        let subline = [event.url, event.detail]
            .compactMap { $0 }
            .first { !$0.isEmpty && $0 != summary }

        return HStack(alignment: .top, spacing: 10) {
            Text(timeText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 62, alignment: .leading)
                .padding(.top, 1)

            Text(event.kind)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.56, green: 0.72, blue: 1.0))
                .frame(width: 168, alignment: .leading)
                .lineLimit(1)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let subline {
                    Text(subline)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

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

    private var historyLibraryPanel: some View {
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
        .contextMenu {
            Button("新しいタブで開く") {
                if let url = entry.url {
                    store.openTab(url: url, activate: true)
                    closeDrawer()
                }
            }
            Button("URL をコピー") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.urlString, forType: .string)
                store.showToast("Copied URL")
            }
            Divider()
            Button("履歴から削除", role: .destructive) {
                store.deleteHistoryEntry(entry.id)
            }
        }
    }

    private func closeDrawer() {
        withAnimation(.easeInOut(duration: 0.2)) {
            store.isHistoryDrawerPresented = false
        }
    }
}

private struct SpaceCardFolderTreeView: View {
    let store: BrowserStore
    let folder: TabFolder
    let space: Space
    let depth: Int
    let onSelectTab: (BrowserTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ArcFolderIconView(isOpen: true, size: 17)
                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(6 + depth * 14))
            .padding(.vertical, 4)

            ForEach(space.tabs(inFolder: folder.id)) { tab in
                HStack(spacing: 9) {
                    FaviconView(
                        host: URLResolver.host(for: tab.url),
                        iconURL: tab.faviconURL,
                        fallbackText: tab.displayTitle,
                        size: 15,
                        isDarkBackground: true
                    )
                    Text(tab.displayTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(6 + (depth + 1) * 14))
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .onTapGesture {
                    onSelectTab(tab)
                }
            }

            ForEach(space.childFolders(of: folder.id)) { sub in
                SpaceCardFolderTreeView(
                    store: store,
                    folder: sub,
                    space: space,
                    depth: depth + 1,
                    onSelectTab: onSelectTab
                )
            }
        }
    }
}
