import AppKit
import SwiftUI

/// Redesigned Activity dashboard panel (#145):
/// Fixed 4-card KPI summary + 24-hour activity density bar + single-row menu filter bar +
/// sharp-gradient timeline list with Japanese event labels & Google Inbox-style consecutive event bundling.
internal struct ActivityDashboardPanelView: View {
    @Bindable var store: BrowserStore
    let surface: LibraryDrawerSurfacePalette
    let onClose: () -> Void

    @State private var dayStamps: [String] = []
    @State private var selectedDay: String?
    @State private var rawEvents: [BehaviorLogEvent] = []
    @State private var searchQuery: String = ""
    @State private var categoryFilter: ActivityCategory? = nil
    @State private var spaceFilter: HistorySpaceFilter = .all
    @State private var selectedHour: Int? = nil
    @State private var issuesOnly: Bool = false
    @State private var expandedRowID: String? = nil
    @State private var expandedBundleIDs: Set<String> = []
    @State private var snapshot: ActivityTimelineSnapshot = ActivityTimelineSnapshot(
        summary: ActivityDashboardSummary(
            totalEvents: 0,
            activeSpaceCount: 0,
            issueCount: 0,
            topIssueHint: L10n.tr("異常なし"),
            blockedCount: 0,
            blockedHint: L10n.tr("遮断なし"),
            powerEventCount: 0,
            powerHint: L10n.tr("待機中")
        ),
        hourBuckets: (0..<24).map { ActivityHourBucket(hour: $0, totalCount: 0, errorCount: 0, warningCount: 0) },
        rows: [],
        displayRows: []
    )

    private static let dayStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var hasDeletedSpaceEvents: Bool {
        let knownIDs = Set(store.spaces.map(\.id))
        return rawEvents.contains { event in
            guard let raw = event.space, let sid = UUID(uuidString: raw) else { return false }
            return !knownIDs.contains(sid)
        }
    }

    private var hasActiveFilter: Bool {
        categoryFilter != nil
            || spaceFilter != .all
            || selectedHour != nil
            || issuesOnly
            || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar

            Divider()
                .opacity(0.18)

            if dayStamps.isEmpty {
                emptyNoLogsView
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 11) {
                        kpiSummaryGrid
                        hourlyActivityBar
                        singleRowFilterBar

                        if snapshot.displayRows.isEmpty {
                            emptyFilteredView
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(snapshot.displayRows) { displayRow in
                                    switch displayRow {
                                    case .bundle(let bundle):
                                        ActivityTimelineBundleRowView(
                                            bundle: bundle,
                                            surface: surface,
                                            onToggleExpand: {
                                                toggleBundle(bundle.id)
                                            }
                                        )
                                    case .entry(let row):
                                        ActivityTimelineRowView(
                                            row: row,
                                            surface: surface,
                                            isExpanded: expandedRowID == row.id,
                                            onToggleExpand: {
                                                expandedRowID = (expandedRowID == row.id) ? nil : row.id
                                            },
                                            onCopyDetail: { text in
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(text, forType: .string)
                                                store.showToast(L10n.tr("ログ詳細をコピーしました"))
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 18)
                }
            }
        }
        .onAppear {
            reloadActivity(selectLatestDay: true)
        }
        .onChange(of: selectedDay) { _, _ in
            expandedRowID = nil
            expandedBundleIDs.removeAll()
            selectedHour = nil
            reloadActivity()
        }
        .onChange(of: searchQuery) { _, _ in rebuildSnapshot() }
        .onChange(of: categoryFilter) { _, _ in rebuildSnapshot() }
        .onChange(of: spaceFilter) { _, _ in rebuildSnapshot() }
        .onChange(of: selectedHour) { _, _ in rebuildSnapshot() }
        .onChange(of: issuesOnly) { _, _ in rebuildSnapshot() }
        .onChange(of: store.spaces.map(HistorySourceKey.Badge.init)) { _, badges in
            if case .space(let id) = spaceFilter, !badges.contains(where: { $0.id == id }) {
                spaceFilter = .all
            } else if spaceFilter == .deletedSpaces && !hasDeletedSpaceEvents {
                spaceFilter = .all
            } else {
                rebuildSnapshot()
            }
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Text(L10n.tr("アクティビティ"))
                .font(.system(size: 16.5, weight: .bold))
                .foregroundStyle(Color.drawerInk.opacity(0.95))

            ArchMenu(store: store, entries: {
                dayStamps.map { day in
                    .item(dayLabel(day), isChecked: selectedDay == day) { selectedDay = day }
                }
            }) { _ in
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11.5))
                    Text(selectedDay.map(dayLabel) ?? L10n.tr("日付"))
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(0.65)
                }
                .foregroundStyle(Color.drawerInk.opacity(0.86))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.drawerInk.opacity(0.09), lineWidth: 0.75)
                )
            }
            .fixedSize()
            .disabled(dayStamps.isEmpty)

            Spacer(minLength: 8)

            if store.responseTimingID != nil {
                Button {
                    store.stopResponseTiming()
                    reloadActivity()
                } label: {
                    Label(L10n.tr("計測を停止"), systemImage: "stop.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.red.opacity(0.80), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("実行中の通信計測を停止します。一時無効にしたフィルターも自動で元に戻ります。"))
            } else if store.canStartResponseTiming {
                ArchMenu(store: store, entries: {
                    [
                        .item(L10n.tr("フィルター有効で計測"), systemImage: "stopwatch") {
                            store.startResponseTiming(bypassFilterForTab: false)
                            onClose()
                        },
                        .item(L10n.tr("一時的に無効化して再読み込み・比較"), systemImage: "arrow.clockwise") {
                            store.startResponseTiming(bypassFilterForTab: true)
                            store.reloadActiveTab()
                            onClose()
                        }
                    ]
                }) { _ in
                    HStack(spacing: 5) {
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11.5))
                        Text(L10n.tr("通信を計測"))
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .opacity(0.75)
                    }
                    .foregroundStyle(Color.drawerInk.opacity(0.92))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(surface.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(surface.accentColor.opacity(0.42), lineWidth: 0.75)
                    )
                }
                .fixedSize()
                .help(L10n.tr("このタブの通信を最長2分計測します。フィルター一時無効での比較計測にも対応します。本文は記録しません。"))
            }

            Button {
                reloadActivity()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.drawerInk.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("再読み込み"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 11)
    }

    // MARK: - Fixed 4-Block KPI Summary Cards

    private var kpiSummaryGrid: some View {
        let s = snapshot.summary
        let redAccent = Color.drawerAccent(RGBAColor(red: 0.97, green: 0.44, blue: 0.44))
        let amberAccent = Color.drawerAccent(RGBAColor(red: 0.98, green: 0.75, blue: 0.24))
        let greenAccent = Color.drawerAccent(RGBAColor(red: 0.28, green: 0.84, blue: 0.62))

        return HStack(spacing: 8) {
            kpiCard(
                title: L10n.tr("本日の記録"),
                value: L10n.tr("\(s.totalEvents) 件"),
                subtitle: s.activeSpaceCount > 0 ? L10n.tr("\(s.activeSpaceCount) スペース") : L10n.tr("記録中"),
                accent: surface.accentColor,
                isActive: !hasActiveFilter
            ) {
                resetFilters()
            }

            kpiCard(
                title: L10n.tr("異常・遅延"),
                value: L10n.tr("\(s.issueCount) 件"),
                subtitle: s.topIssueHint,
                accent: s.issueCount > 0 ? redAccent : Color.drawerInk.opacity(0.65),
                isActive: issuesOnly
            ) {
                issuesOnly.toggle()
                if issuesOnly { categoryFilter = nil }
            }

            kpiCard(
                title: L10n.tr("広告ブロック"),
                value: L10n.tr("\(s.blockedCount) 件"),
                subtitle: s.blockedHint,
                accent: amberAccent,
                isActive: categoryFilter == .adBlock
            ) {
                categoryFilter = (categoryFilter == .adBlock) ? nil : .adBlock
                issuesOnly = false
            }

            kpiCard(
                title: L10n.tr("省電力停止"),
                value: L10n.tr("\(s.powerEventCount) 件"),
                subtitle: s.powerHint,
                accent: greenAccent,
                isActive: categoryFilter == .power
            ) {
                categoryFilter = (categoryFilter == .power) ? nil : .power
                issuesOnly = false
            }
        }
    }

    private func kpiCard(
        title: String,
        value: String,
        subtitle: String,
        accent: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(value)
                    .font(.system(size: 17.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.drawerInk.opacity(0.48))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                isActive ? accent.opacity(0.14) : surface.cardFill,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isActive ? accent.opacity(0.60) : Color.drawerInk.opacity(0.08),
                        lineWidth: isActive ? 1.1 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 24-Hour Activity Density Bar

    private var hourlyActivityBar: some View {
        let maxCount = max(1, snapshot.hourBuckets.map(\.totalCount).max() ?? 1)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(L10n.tr("時間帯アクティビティ"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.drawerInk.opacity(0.76))

                if let hour = selectedHour {
                    Text(L10n.tr("\(hour):00台"))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(surface.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(surface.accentColor.opacity(0.20), in: Capsule())

                    Button(L10n.tr("解除")) {
                        selectedHour = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.62))
                }

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    legendItem(color: Color(red: 0.97, green: 0.44, blue: 0.44), label: L10n.tr("エラー"))
                    legendItem(color: Color(red: 0.98, green: 0.75, blue: 0.24), label: L10n.tr("警告"))
                    legendItem(color: Color(red: 0.38, green: 0.65, blue: 0.98), label: L10n.tr("通常"))
                }
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(snapshot.hourBuckets) { bucket in
                    let isSelected = selectedHour == bucket.hour
                    let ratio = bucket.totalCount == 0 ? 0.0 : Double(bucket.totalCount) / Double(maxCount)
                    let barHeight: CGFloat = bucket.totalCount == 0 ? 3 : max(6, CGFloat(ratio) * 24)

                    Button {
                        if bucket.totalCount > 0 || isSelected {
                            selectedHour = isSelected ? nil : bucket.hour
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(bucket.barColor.color.opacity(bucket.totalCount > 0 ? 0.92 : 0.42))
                                .frame(maxWidth: .infinity)
                                .frame(height: barHeight)

                            Text(bucket.hour % 3 == 0 || isSelected ? "\(bucket.hour)" : "")
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(isSelected ? Color.drawerInk : Color.drawerInk.opacity(0.42))
                                .frame(height: 10)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .padding(.horizontal, 1)
                        .padding(.vertical, 2)
                        .background(
                            isSelected ? surface.accentColor.opacity(0.20) : .clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(isSelected ? surface.accentColor.opacity(0.75) : .clear, lineWidth: 0.85)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("\(bucket.hour):00台 — \(bucket.totalCount)件") + (bucket.errorCount > 0 ? L10n.tr("（エラー \(bucket.errorCount)件）") : ""))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.drawerWell.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.drawerInk.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.drawerInk.opacity(0.50))
        }
    }

    // MARK: - Single-Row Filter Bar

    private var singleRowFilterBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.drawerInk.opacity(0.45))

                TextField(L10n.tr("ログを検索…"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.drawerInk.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(surface.searchBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.drawerInk.opacity(0.09), lineWidth: 0.75)
            )

            ArchMenu(store: store, entries: {
                [.item(L10n.tr("すべて"), isChecked: categoryFilter == nil) { categoryFilter = nil }, .divider]
                    + ActivityCategory.allCases.map { cat in
                        .item(cat.localizedName, swatchColor: cat.accentColor.color,
                              isChecked: categoryFilter == cat) { categoryFilter = cat }
                    }
            }) { _ in
                filterMenuLabel(
                    title: categoryFilter.map { L10n.tr("種別: \($0.localizedName)") } ?? L10n.tr("種別: すべて"),
                    isActive: categoryFilter != nil,
                    accent: categoryFilter?.accentColor.color ?? surface.accentColor
                )
            }
            .fixedSize()

            ArchMenu(store: store, entries: {
                var items: [ThemedContextMenuEntry] = [
                    .item(L10n.tr("すべて"), isChecked: spaceFilter == .all) { spaceFilter = .all },
                    .divider
                ]
                for space in store.spaces {
                    items.append(.item(space.name, swatchColor: HistorySpaceBadge.vividAccent(for: space).color,
                                       isChecked: spaceFilter == .space(space.id)) { spaceFilter = .space(space.id) })
                }
                if hasDeletedSpaceEvents {
                    items.append(.divider)
                    items.append(.item(L10n.tr("削除済みスペース"), swatchColor: HistorySpaceBadge.deletedGray.color,
                                       isChecked: spaceFilter == .deletedSpaces) {
                        spaceFilter = .deletedSpaces
                    })
                }
                return items
            }) { _ in
                filterMenuLabel(
                    title: spaceFilterLabel,
                    isActive: spaceFilter != .all,
                    accent: surface.accentColor
                )
            }
            .fixedSize()

            Button {
                issuesOnly.toggle()
            } label: {
                Text(L10n.tr("異常のみ"))
                    .font(.system(size: 11.5, weight: issuesOnly ? .semibold : .regular))
                    .foregroundStyle(issuesOnly ? Color.drawerInk : Color.drawerInk.opacity(0.76))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        issuesOnly ? Color.red.opacity(0.32) : Color.drawerInk.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(issuesOnly ? Color.red.opacity(0.68) : Color.drawerInk.opacity(0.10), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)

            if hasActiveFilter {
                Button(L10n.tr("リセット")) {
                    resetFilters()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(surface.accentColor)
                .padding(.horizontal, 4)
            } else {
                Text(L10n.tr("\(snapshot.rows.count)件"))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Color.drawerInk.opacity(0.45))
                    .padding(.leading, 2)
            }
        }
    }

    private func filterMenuLabel(title: String, isActive: Bool, accent: Color) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .frame(maxWidth: 115)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .opacity(0.65)
        }
        .foregroundStyle(isActive ? Color.drawerInk : Color.drawerInk.opacity(0.80))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(
            isActive ? accent.opacity(0.24) : Color.drawerInk.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isActive ? accent.opacity(0.62) : Color.drawerInk.opacity(0.10), lineWidth: 0.75)
        )
    }

    private var spaceFilterLabel: String {
        switch spaceFilter {
        case .all:
            return L10n.tr("すべてのスペース")
        case .deletedSpaces:
            return L10n.tr("削除済み")
        case .space(let id):
            if let name = store.spaces.first(where: { $0.id == id })?.name {
                return name
            }
            return L10n.tr("削除済み")
        }
    }

    // MARK: - Empty States

    private var emptyNoLogsView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color.drawerInk.opacity(0.30))
            Text(L10n.tr("アクティビティはまだありません"))
                .font(.subheadline)
                .foregroundStyle(Color.drawerInk.opacity(0.55))
            Text(L10n.tr("設定の Power タブで行動ログが有効な間、タブやアプリの行動がここに記録されます。"))
                .font(.caption)
                .foregroundStyle(Color.drawerInk.opacity(0.40))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyFilteredView: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Color.drawerInk.opacity(0.32))
            Text(L10n.tr("条件に一致する記録はありません"))
                .font(.system(size: 13))
                .foregroundStyle(Color.drawerInk.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    // MARK: - Data Reload & Rebuild

    private func reloadActivity(selectLatestDay: Bool = false) {
        dayStamps = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
        let selectionIsValid = selectedDay.map { dayStamps.contains($0) } ?? false
        if selectLatestDay || !selectionIsValid {
            if selectedDay != dayStamps.first {
                selectedDay = dayStamps.first
                return // 日付変更の onChange で一度だけ読み込む
            }
        }
        if let day = selectedDay {
            rawEvents = BehaviorLogReader.events(in: store.behaviorLogDirectory, dayStamp: day)
        } else {
            rawEvents = []
        }
        rebuildSnapshot()
    }

    private func rebuildSnapshot() {
        snapshot = ActivityTimelineBuilder.build(
            events: rawEvents,
            spaces: store.spaces,
            categoryFilter: categoryFilter,
            spaceFilter: spaceFilter,
            selectedHour: selectedHour,
            issuesOnly: issuesOnly,
            query: searchQuery,
            bundleConsecutiveEvents: true,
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
            rebuildSnapshot()
        }
    }

    private func resetFilters() {
        categoryFilter = nil
        spaceFilter = .all
        selectedHour = nil
        issuesOnly = false
        searchQuery = ""
    }

    private func dayLabel(_ dayStamp: String) -> String {
        let today = Self.dayStampFormatter.string(from: Date())
        let yesterday = Self.dayStampFormatter.string(from: Date().addingTimeInterval(-86_400))
        if dayStamp == today { return L10n.tr("\(dayStamp)（今日）") }
        if dayStamp == yesterday { return L10n.tr("\(dayStamp)（昨日）") }
        return dayStamp
    }
}

// MARK: - Google Inbox-Style Consecutive Event Bundle Row
