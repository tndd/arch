import AppKit
import SwiftUI

/// Fixed column widths shared across single rows and bundled rows so the URL / summary column
/// aligns vertically to the exact pixel (#145).
private enum ActivityColumnMetrics {
    static let axisWidth: CGFloat = 24
    static let timeWidth: CGFloat = 58
    static let labelColumnWidth: CGFloat = 108
    /// Fixed trailing Space slot width so right-aligned stack pills line up vertically across rows.
    static let spaceBadgeSlotWidth: CGFloat = 80
}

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
            topIssueHint: "異常なし",
            blockedCount: 0,
            blockedHint: "遮断なし",
            powerEventCount: 0,
            powerHint: "待機中"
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
                                                store.showToast("ログ詳細をコピーしました")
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
        .onChange(of: store.spaces) { _, _ in rebuildSnapshot() }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Text("アクティビティ")
                .font(.system(size: 16.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.95))

            Menu {
                ForEach(dayStamps, id: \.self) { day in
                    Button {
                        selectedDay = day
                    } label: {
                        Label(dayLabel(day), systemImage: selectedDay == day ? "checkmark" : "")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11.5))
                    Text(selectedDay.map(dayLabel) ?? "日付")
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(0.65)
                }
                .foregroundStyle(.white.opacity(0.86))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(dayStamps.isEmpty)

            Spacer(minLength: 8)

            if store.responseTimingID != nil {
                Button {
                    store.stopResponseTiming()
                    reloadActivity()
                } label: {
                    Label("計測を停止", systemImage: "stop.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.red.opacity(0.80), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("実行中の通信計測を停止します。一時無効にしたフィルターも自動で元に戻ります。")
            } else if store.canStartResponseTiming {
                Menu {
                    Button("フィルター有効で計測（通常設定）") {
                        store.startResponseTiming(bypassFilterForTab: false)
                        onClose()
                    }
                    Button("フィルター一時無効で比較計測（再読み込み）") {
                        store.startResponseTiming(bypassFilterForTab: true)
                        store.reloadActiveTab()
                        onClose()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11.5))
                        Text("通信を計測")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .opacity(0.75)
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(surface.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(surface.accentColor.opacity(0.42), lineWidth: 0.75)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("このタブの通信を最長2分計測します。フィルター一時無効での比較計測にも対応します。本文は記録しません。")
            }

            Button {
                reloadActivity()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("再読み込み")
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 11)
    }

    // MARK: - Fixed 4-Block KPI Summary Cards

    private var kpiSummaryGrid: some View {
        let s = snapshot.summary
        let redAccent = Color(red: 0.97, green: 0.44, blue: 0.44)
        let amberAccent = Color(red: 0.98, green: 0.75, blue: 0.24)
        let greenAccent = Color(red: 0.28, green: 0.84, blue: 0.62)

        return HStack(spacing: 8) {
            kpiCard(
                title: "本日の記録",
                value: "\(s.totalEvents) 件",
                subtitle: s.activeSpaceCount > 0 ? "\(s.activeSpaceCount) スペース" : "記録中",
                accent: surface.accentColor,
                isActive: !hasActiveFilter
            ) {
                resetFilters()
            }

            kpiCard(
                title: "異常・遅延",
                value: "\(s.issueCount) 件",
                subtitle: s.topIssueHint,
                accent: s.issueCount > 0 ? redAccent : Color.white.opacity(0.65),
                isActive: issuesOnly
            ) {
                issuesOnly.toggle()
                if issuesOnly { categoryFilter = nil }
            }

            kpiCard(
                title: "広告ブロック",
                value: "\(s.blockedCount) 件",
                subtitle: s.blockedHint,
                accent: amberAccent,
                isActive: categoryFilter == .adBlock
            ) {
                categoryFilter = (categoryFilter == .adBlock) ? nil : .adBlock
                issuesOnly = false
            }

            kpiCard(
                title: "省電力停止",
                value: "\(s.powerEventCount) 件",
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
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(value)
                    .font(.system(size: 17.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.48))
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
                        isActive ? accent.opacity(0.60) : Color.white.opacity(0.08),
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
                Text("時間帯アクティビティ")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))

                if let hour = selectedHour {
                    Text("\(hour):00台")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(surface.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(surface.accentColor.opacity(0.20), in: Capsule())

                    Button("解除") {
                        selectedHour = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                }

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    legendItem(color: Color(red: 0.97, green: 0.44, blue: 0.44), label: "エラー")
                    legendItem(color: Color(red: 0.98, green: 0.75, blue: 0.24), label: "警告")
                    legendItem(color: Color(red: 0.38, green: 0.65, blue: 0.98), label: "通常")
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
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.42))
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
                    .help("\(bucket.hour):00台 — \(bucket.totalCount)件" + (bucket.errorCount > 0 ? "（エラー \(bucket.errorCount)件）" : ""))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.50))
        }
    }

    // MARK: - Single-Row Filter Bar

    private var singleRowFilterBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))

                TextField("ログを検索…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(surface.searchBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
            )

            Menu {
                Button {
                    categoryFilter = nil
                } label: {
                    Label("すべて", systemImage: categoryFilter == nil ? "checkmark" : "")
                }
                Divider()
                ForEach(ActivityCategory.allCases) { cat in
                    Button {
                        categoryFilter = cat
                    } label: {
                        Label(cat.localizedName, systemImage: categoryFilter == cat ? "checkmark" : "")
                    }
                }
            } label: {
                filterMenuLabel(
                    title: categoryFilter.map { "種別: \($0.localizedName)" } ?? "種別: すべて",
                    isActive: categoryFilter != nil,
                    accent: categoryFilter?.accentColor.color ?? surface.accentColor
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Menu {
                Button {
                    spaceFilter = .all
                } label: {
                    Label("すべて", systemImage: spaceFilter == .all ? "checkmark" : "")
                }
                Divider()
                ForEach(store.spaces) { space in
                    Button {
                        spaceFilter = .space(space.id)
                    } label: {
                        Label(space.name, systemImage: spaceFilter == .space(space.id) ? "checkmark" : "")
                    }
                }
                Button {
                    spaceFilter = .deletedSpaces
                } label: {
                    Label("削除済みスペース", systemImage: spaceFilter == .deletedSpaces ? "checkmark" : "")
                }
            } label: {
                filterMenuLabel(
                    title: spaceFilterLabel,
                    isActive: spaceFilter != .all,
                    accent: surface.accentColor
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Button {
                issuesOnly.toggle()
            } label: {
                Text("異常のみ")
                    .font(.system(size: 11.5, weight: issuesOnly ? .semibold : .regular))
                    .foregroundStyle(issuesOnly ? .white : .white.opacity(0.76))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        issuesOnly ? Color.red.opacity(0.32) : Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(issuesOnly ? Color.red.opacity(0.68) : Color.white.opacity(0.10), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)

            if hasActiveFilter {
                Button("リセット") {
                    resetFilters()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(surface.accentColor)
                .padding(.horizontal, 4)
            } else {
                Text("\(snapshot.rows.count)件")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.leading, 2)
            }
        }
    }

    private func filterMenuLabel(title: String, isActive: Bool, accent: Color) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .opacity(0.65)
        }
        .foregroundStyle(isActive ? .white : .white.opacity(0.80))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(
            isActive ? accent.opacity(0.24) : Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isActive ? accent.opacity(0.62) : Color.white.opacity(0.10), lineWidth: 0.75)
        )
    }

    private var spaceFilterLabel: String {
        switch spaceFilter {
        case .all:
            return "Space: すべて"
        case .deletedSpaces:
            return "Space: 削除済み"
        case .space(let id):
            if let name = store.spaces.first(where: { $0.id == id })?.name {
                return "Space: \(name)"
            }
            return "Space: 削除済み"
        }
    }

    // MARK: - Empty States

    private var emptyNoLogsView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.30))
            Text("アクティビティはまだありません")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.55))
            Text("設定の Power タブで行動ログが有効な間、タブやアプリの行動がここに記録されます。")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.40))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyFilteredView: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.white.opacity(0.32))
            Text("条件に一致する記録はありません")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    // MARK: - Data Reload & Rebuild

    private func reloadActivity(selectLatestDay: Bool = false) {
        dayStamps = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
        let selectionIsValid = selectedDay.map { dayStamps.contains($0) } ?? false
        if selectLatestDay || !selectionIsValid {
            selectedDay = dayStamps.first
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
        if dayStamp == today { return "\(dayStamp)（今日）" }
        if dayStamp == yesterday { return "\(dayStamp)（昨日）" }
        return dayStamp
    }
}

// MARK: - Google Inbox-Style Consecutive Event Bundle Row

private struct ActivityTimelineBundleRowView: View {
    let bundle: ActivityTimelineBundleItem
    let surface: LibraryDrawerSurfacePalette
    let onToggleExpand: () -> Void

    @State private var isHovered: Bool = false

    private let cardCornerRadius: CGFloat = 12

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

    private var rowBackground: Color {
        if bundle.severity == .error {
            return Color.red.opacity(isHovered ? 0.18 : 0.13)
        }
        if bundle.severity == .warning {
            return Color.orange.opacity(isHovered ? 0.15 : 0.10)
        }
        return isHovered ? surface.cardHoverFill : (bundle.isExpanded ? bundle.nodeColor.color.opacity(0.12) : surface.cardFill.opacity(1.18))
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            bundleCardColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = bundle.nodeColor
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
                    .frame(width: 2, height: max(0, geo.size.height - midY))
                    .position(x: midX, y: midY + max(0, geo.size.height - midY) * 0.5)
                }

                // Double-ring stack node
                Circle()
                    .fill(surface.backgroundBottom)
                    .frame(width: 13.5, height: 13.5)
                    .overlay(
                        Circle()
                            .strokeBorder(dotColor.opacity(bundle.isExpanded ? 0.95 : 0.78), lineWidth: 1.5)
                    )
                    .position(x: midX, y: midY)

                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: dotColor.opacity(0.45), radius: 3)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: ActivityColumnMetrics.axisWidth)
    }

    private var bundleCardColumn: some View {
        let badgeColor = bundle.nodeColor.color

        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(bundle.latestTimeLabel)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.50))
                    .frame(width: ActivityColumnMetrics.timeWidth, alignment: .leading)

                // Strictly fixed-width label column so URL/summary column aligns identically with single rows
                HStack(spacing: 0) {
                    Text(bundle.localizedLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Spacer(minLength: 0)
                }
                .frame(width: ActivityColumnMetrics.labelColumnWidth, alignment: .leading)

                Text(bundle.summaryText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Right-aligned stack badge next to fixed-width Space slot
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 8.5))
                        Text("×\(bundle.count)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        Image(systemName: bundle.isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(bundle.isExpanded ? .white : badgeColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        (bundle.isExpanded ? badgeColor.opacity(0.45) : badgeColor.opacity(0.20)),
                        in: Capsule()
                    )
                    .fixedSize(horizontal: true, vertical: false)

                    Group {
                        if let spaceBadge = bundle.spaceBadge, !spaceBadge.name.isEmpty {
                            ActivitySpacePillView(spaceBadge: spaceBadge)
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                    .frame(width: ActivityColumnMetrics.spaceBadgeSlotWidth, alignment: .trailing)
                }
            }
            .padding(.horizontal, 11)
            .padding(.top, 8.5)
            .padding(.bottom, bundle.isExpanded ? 8.5 : 5.5)

            // Subtle stacked-card edge indicator when collapsed
            if !bundle.isExpanded {
                HStack(spacing: 0) {
                    Spacer(minLength: 16)
                    Capsule()
                        .fill(badgeColor.opacity(0.30))
                        .frame(height: 1.8)
                    Spacer(minLength: 16)
                }
                .padding(.bottom, 2.5)
            }
        }
        .background(rowBackground, in: cardShape)
        .overlay(alignment: .leading) {
            if bundle.isExpanded {
                Rectangle()
                    .fill(badgeColor.opacity(0.85))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if bundle.cardPosition == .middle || bundle.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.055))
                    .frame(height: 0.75)
                    .padding(.leading, 11)
            }
        }
        .contentShape(cardShape)
        .onTapGesture {
            onToggleExpand()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .help("\(bundle.localizedLabel) ×\(bundle.count)（\(bundle.timeRangeLabel)）— クリックで展開")
    }
}

// MARK: - Timeline Log Row (Fixed Column Alignment + Sharp-Gradient Axis + Compact Details)

private struct ActivityTimelineRowView: View {
    let row: ActivityTimelineRow
    let surface: LibraryDrawerSurfacePalette
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onCopyDetail: (String) -> Void

    @State private var isHovered: Bool = false

    private let cardCornerRadius: CGFloat = 12

    private var isBundledChild: Bool {
        row.bundleID != nil
    }

    private var cardShape: UnevenRoundedRectangle {
        let top: CGFloat = (row.cardPosition == .single || row.cardPosition == .first) ? cardCornerRadius : 0
        let bottom: CGFloat = (row.cardPosition == .single || row.cardPosition == .last) ? cardCornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    private var rowBackground: Color {
        if row.severity == .error {
            return Color.red.opacity(isHovered ? 0.16 : (isBundledChild ? 0.08 : 0.11))
        }
        if row.severity == .warning {
            return Color.orange.opacity(isHovered ? 0.13 : (isBundledChild ? 0.06 : 0.08))
        }
        if isHovered {
            return surface.cardHoverFill
        }
        return isBundledChild ? Color.black.opacity(0.16) : surface.cardFill
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            rowCardColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = row.nodeColor
        let dotColor = selfRGBA.color

        return GeometryReader { geo in
            let midX = geo.size.width * 0.5
            let midY: CGFloat = isExpanded ? 18 : (geo.size.height * 0.5)

            ZStack {
                if row.topConnector != .none {
                    let topShape: TimelineGradientShape = (row.topConnector == .solid && row.topConnectorNeedsGradient)
                        ? .sharpFromTopEdge
                        : .uniform
                    let topEdgeColor = (topShape == .sharpFromTopEdge)
                        ? row.topConnectorColor.blended(with: selfRGBA, fraction: 0.5)
                        : (row.topConnector == .dashed ? row.topConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: row.topConnector,
                        topRGBA: topEdgeColor,
                        bottomRGBA: row.topConnector == .dashed ? row.topConnectorColor : selfRGBA,
                        transitionShape: topShape
                    )
                    .frame(width: 2, height: midY)
                    .position(x: midX, y: midY * 0.5)
                }

                if row.bottomConnector != .none {
                    let bottomShape: TimelineGradientShape = (row.bottomConnector == .solid && row.bottomConnectorNeedsGradient)
                        ? .sharpToBottomEdge
                        : .uniform
                    let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                        ? selfRGBA.blended(with: row.bottomConnectorColor, fraction: 0.5)
                        : (row.bottomConnector == .dashed ? row.bottomConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: row.bottomConnector,
                        topRGBA: row.bottomConnector == .dashed ? row.bottomConnectorColor : selfRGBA,
                        bottomRGBA: bottomEdgeColor,
                        transitionShape: bottomShape
                    )
                    .frame(width: 2, height: max(0, geo.size.height - midY))
                    .position(x: midX, y: midY + max(0, geo.size.height - midY) * 0.5)
                }

                Circle()
                    .fill(dotColor.opacity(isBundledChild ? 0.72 : 1.0))
                    .frame(width: isBundledChild ? 5.5 : 8.5, height: isBundledChild ? 5.5 : 8.5)
                    .shadow(color: dotColor.opacity(0.42), radius: isBundledChild ? 2 : 3.5)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: ActivityColumnMetrics.axisWidth)
    }

    private var rowCardColumn: some View {
        let badgeColor = row.nodeColor.color

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Text(row.timeLabel)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.48))
                    .frame(width: ActivityColumnMetrics.timeWidth, alignment: .leading)

                // Fixed-width label column so URL/summary always starts at the exact same X offset
                HStack(spacing: 0) {
                    Text(row.localizedLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(badgeColor.opacity(isBundledChild ? 0.85 : 1.0))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Spacer(minLength: 0)
                }
                .frame(width: ActivityColumnMetrics.labelColumnWidth, alignment: .leading)

                Text(row.summaryText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !isBundledChild {
                    Group {
                        if let spaceBadge = row.spaceBadge, !spaceBadge.name.isEmpty {
                            ActivitySpacePillView(spaceBadge: spaceBadge)
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                    .frame(width: ActivityColumnMetrics.spaceBadgeSlotWidth, alignment: .trailing)
                }
            }

            if isExpanded {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("kind: \(row.event.kind)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.56))

                        if let url = row.event.url, !url.isEmpty {
                            Text(url)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(surface.accentColor.opacity(0.90))
                                .textSelection(.enabled)
                        }

                        if let detail = row.detailText, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.72))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        let copied = [row.event.ts, row.event.kind, row.event.title, row.event.url, row.event.detail]
                            .compactMap { $0 }
                            .joined(separator: " | ")
                        onCopyDetail(copied)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.70))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("このログ行をコピー")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, isBundledChild ? 6.5 : 8)
        .background(rowBackground, in: cardShape)
        .overlay(alignment: .leading) {
            if isBundledChild {
                Rectangle()
                    .fill(badgeColor.opacity(0.70))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if row.cardPosition == .middle || row.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 0.75)
                    .padding(.leading, 11)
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

private struct ActivitySpacePillView: View {
    let spaceBadge: HistorySpaceBadge

    var body: some View {
            HStack(spacing: 4) {
                Circle()
                    .fill(spaceBadge.accentColor.color)
                    .frame(width: 5, height: 5)
                Text(spaceBadge.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(
                spaceBadge.isDeletedSpace
                    ? Color.white.opacity(0.52)
                    : spaceBadge.accentColor.color.opacity(0.94)
            )
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(spaceBadge.accentColor.color.opacity(0.14), in: Capsule())
    }
}
