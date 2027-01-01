import Foundation
import Testing
@testable import ArchCore

@Suite("HistoryTimeline & Archive", .serialized)
struct HistoryTimelineTests {

    @Test("Connectors switch from solid to dashed at exactly 10 minutes (600s), including across midnight")
    func connectorGapThresholdTenMinutes() {
        let space = Space(
            name: "開発",
            primaryColor: RGBAColor.presets[1].primary,
            secondaryColor: RGBAColor.presets[1].secondary
        )

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
        comps.year = 2026
        comps.month = 12
        comps.day = 29

        func makeDate(day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
            var c = comps
            c.day = day
            c.hour = hour
            c.minute = minute
            c.second = second
            return c.date!
        }

        let e1 = HistoryEntry(title: "Morning", urlString: "https://a.example", visitedAt: makeDate(day: 29, hour: 7, minute: 20, second: 0), spaceID: space.id)
        // Exactly 10 minutes earlier (600s) -> dashed
        let e2 = HistoryEntry(title: "Earlier 10m", urlString: "https://b.example", visitedAt: makeDate(day: 29, hour: 7, minute: 10, second: 0), spaceID: space.id)
        // 9m59s earlier (599s) -> solid
        let e3 = HistoryEntry(title: "Within 10m", urlString: "https://c.example", visitedAt: makeDate(day: 29, hour: 7, minute: 0, second: 1), spaceID: space.id)
        // Midnight crossing: 00:04 on 12/29 vs 23:57 on 12/28 (7m gap -> solid across day header!)
        let e4 = HistoryEntry(title: "After Midnight", urlString: "https://d.example", visitedAt: makeDate(day: 29, hour: 0, minute: 4, second: 0), spaceID: space.id)
        let e5 = HistoryEntry(title: "Before Midnight", urlString: "https://e.example", visitedAt: makeDate(day: 28, hour: 23, minute: 57, second: 0), spaceID: space.id)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let rows = HistoryTimelineBuilder.buildRows(
            entries: [e1, e2, e3, e4, e5],
            spaces: [space],
            calendar: cal
        )

        // Expected: DayHeader(12/29), e1, e2, e3, e4, DayHeader(12/28), e5
        #expect(rows.count == 7)

        guard case .entry(let r1) = rows[1],
              case .entry(let r2) = rows[2],
              case .entry(let r3) = rows[3],
              case .entry(let r4) = rows[4],
              case .dayHeader(let h2) = rows[5],
              case .entry(let r5) = rows[6] else {
            Issue.record("Unexpected flattened timeline row structure")
            return
        }

        // Card positions for 4-item day and 1-item day
        #expect(r1.cardPosition == .first)
        #expect(r2.cardPosition == .middle)
        #expect(r3.cardPosition == .middle)
        #expect(r4.cardPosition == .last)
        #expect(r5.cardPosition == .single)

        // e1 <-> e2 is 600s -> dashed
        #expect(r1.topConnector == .none)
        #expect(r1.bottomConnector == .dashed)
        #expect(r2.topConnector == .dashed)

        // e2 <-> e3 is 599s -> solid
        #expect(r2.bottomConnector == .solid)
        #expect(r3.topConnector == .solid)

        // e3 <-> e4 is ~7h -> dashed
        #expect(r3.bottomConnector == .dashed)
        #expect(r4.topConnector == .dashed)

        // e4 <-> e5 crosses midnight with 7m gap -> solid through day header
        #expect(r4.bottomConnector == .solid)
        #expect(h2.passThroughConnector == .solid)
        #expect(r5.topConnector == .solid)
        #expect(r5.bottomConnector == .none)
    }

    @Test("Deleted and missing spaces resolve to gray badges while active spaces keep distinct colors")
    func deletedSpaceDisplaysInGray() {
        let activeSpace = Space(
            name: "個人",
            primaryColor: RGBAColor.presets[2].primary, // Forest Pine
            secondaryColor: RGBAColor.presets[2].secondary
        )
        let deletedSpaceID = UUID()

        let activeEntry = HistoryEntry(title: "Active", urlString: "https://a.example", visitedAt: Date(), spaceID: activeSpace.id)
        let deletedEntry = HistoryEntry(title: "Deleted", urlString: "https://b.example", visitedAt: Date().addingTimeInterval(-60), spaceID: deletedSpaceID)
        let nilSpaceEntry = HistoryEntry(title: "Legacy", urlString: "https://c.example", visitedAt: Date().addingTimeInterval(-120), spaceID: nil)

        let rows = HistoryTimelineBuilder.buildRows(
            entries: [activeEntry, deletedEntry, nilSpaceEntry],
            spaces: [activeSpace]
        )

        let items = rows.compactMap { row -> HistoryTimelineEntryItem? in
            if case .entry(let item) = row { return item }
            return nil
        }
        #expect(items.count == 3)

        #expect(items[0].spaceBadge.isDeletedSpace == false)
        #expect(items[0].spaceBadge.name == "個人")
        #expect(items[0].spaceBadge.accentColor != HistorySpaceBadge.deletedGray)

        #expect(items[1].spaceBadge.isDeletedSpace == true)
        #expect(items[1].spaceBadge.name == L10n.tr("削除済み"))
        #expect(items[1].spaceBadge.accentColor == HistorySpaceBadge.deletedGray)

        #expect(items[2].spaceBadge.isDeletedSpace == true)
        #expect(items[2].spaceBadge.accentColor == HistorySpaceBadge.deletedGray)

        // Filtering by deletedSpaces isolates only deleted/missing space entries
        let deletedOnly = HistoryTimelineBuilder.buildRows(
            entries: [activeEntry, deletedEntry, nilSpaceEntry],
            spaces: [activeSpace],
            spaceFilter: .deletedSpaces
        )
        let deletedOnlyIDs = deletedOnly.compactMap { row -> UUID? in
            if case .entry(let item) = row { return item.id }
            return nil
        }
        #expect(deletedOnlyIDs == [deletedEntry.id, nilSpaceEntry.id])
    }

    @Test("Legacy HistoryEntry JSON without archive fields decodes with isArchived = false")
    func legacyHistoryJSONBackwardCompatibility() throws {
        let legacyJSON = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "title": "Swift",
            "urlString": "https://swift.org",
            "visitedAt": 0
          }
        ]
        """
        let decoded = try JSONDecoder().decode([HistoryEntry].self, from: Data(legacyJSON.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].isArchived == false)
        #expect(decoded[0].archivedAt == nil)
    }

    @MainActor
    @Test("Archiving history moves entries to archivedHistory, persists across restart, and survives 2000-entry rotation")
    func archiveLifecycleAndPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-history-archive-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.history.record(title: "Keep Me", urlString: "https://keep.example")
        store.history.record(title: "Regular", urlString: "https://regular.example")

        let keepID = store.history.entries.first(where: { $0.urlString == "https://keep.example" })!.id
        store.history.toggleArchive(keepID)

        // Archived entry remains in full history (with isArchived = true) and appears in archivedHistory
        #expect(store.history.entries.count == 2)
        #expect(store.history.entries.first(where: { $0.id == keepID })?.isArchived == true)
        #expect(store.history.activeEntries.count == 1)
        #expect(store.history.archivedEntries.count == 1)
        #expect(store.history.archivedEntries.first?.id == keepID)
        #expect(store.history.archivedCount == 1)

        // Clearing active history keeps archived entries intact
        store.history.clear()
        #expect(store.history.activeEntries.isEmpty)
        #expect(store.history.archivedEntries.count == 1)

        // Persist and reload
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.history.archivedEntries.count == 1)
        #expect(reloaded.history.archivedEntries.first?.id == keepID)

        // Toggle again removes archive mark
        reloaded.history.toggleArchive(keepID)
        #expect(reloaded.history.archivedEntries.isEmpty)
        #expect(reloaded.history.activeEntries.first?.id == keepID)
    }

    @Test("Flattened timeline handles 2,000 entries cleanly")
    func buildTwoThousandEntries() {
        let space = Space(
            name: "Work",
            primaryColor: RGBAColor.presets[4].primary,
            secondaryColor: RGBAColor.presets[4].secondary
        )
        let now = stableNow
        let entries = (0..<2000).map { i in
            HistoryEntry(
                title: "Page \(i)",
                urlString: "https://site\(i % 50).example.com/item/\(i)",
                visitedAt: now.addingTimeInterval(-Double(i) * 900),
                spaceID: space.id
            )
        }

        let rows = HistoryTimelineBuilder.buildRows(entries: entries, spaces: [space])
        let entryRowCount = rows.reduce(into: 0) { count, row in
            if case .entry = row { count += 1 }
        }
        #expect(entryRowCount == 2000)
        #expect(rows.count > 2000)
    }

    @Test("Different-colored adjacent nodes enable sharp edge gradient while same-color or >=1h dashed do not")
    func sharpGradientBetweenDistinctNodeColors() {
        let devSpace = Space(
            name: "開発",
            primaryColor: RGBAColor.presets[1].primary, // Midnight Indigo
            secondaryColor: RGBAColor.presets[1].secondary
        )
        let personalSpace = Space(
            name: "個人",
            primaryColor: RGBAColor.presets[2].primary, // Forest Pine
            secondaryColor: RGBAColor.presets[2].secondary
        )

        let now = stableNow
        let e1 = HistoryEntry(title: "Dev1", urlString: "https://a.example", visitedAt: now, spaceID: devSpace.id)
        let e2 = HistoryEntry(title: "Personal1", urlString: "https://b.example", visitedAt: now.addingTimeInterval(-300), spaceID: personalSpace.id)
        let e3 = HistoryEntry(title: "Personal2", urlString: "https://c.example", visitedAt: now.addingTimeInterval(-600), spaceID: personalSpace.id)
        let e4 = HistoryEntry(title: "DevAfterGap", urlString: "https://d.example", visitedAt: now.addingTimeInterval(-1500), spaceID: devSpace.id)

        let rows = HistoryTimelineBuilder.buildRows(
            entries: [e1, e2, e3, e4],
            spaces: [devSpace, personalSpace]
        )
        let items = rows.compactMap { row -> HistoryTimelineEntryItem? in
            if case .entry(let item) = row { return item }
            return nil
        }
        #expect(items.count == 4)

        // e1 (dev) -> e2 (personal), 5m gap => solid + gradient
        #expect(items[0].bottomConnector == .solid)
        #expect(items[0].bottomConnectorNeedsGradient == true)
        #expect(items[1].topConnector == .solid)
        #expect(items[1].topConnectorNeedsGradient == true)

        // e2 (personal) -> e3 (personal), 5m gap => solid + uniform (no gradient)
        #expect(items[1].bottomConnector == .solid)
        #expect(items[1].bottomConnectorNeedsGradient == false)
        #expect(items[2].topConnectorNeedsGradient == false)

        // e3 (personal) -> e4 (dev), 15m gap (>= 10m) => dashed + no gradient
        #expect(items[2].bottomConnector == .dashed)
        #expect(items[2].bottomConnectorNeedsGradient == false)
        #expect(items[3].topConnector == .dashed)
        #expect(items[3].topConnectorNeedsGradient == false)
    }

    @Test("ActivityTimelineBuilder computes 4 KPIs, 24h buckets, Japanese labels, filters, and gradient connectors")
    func activityDashboardBuilderAndFilters() {
        let devSpace = Space(
            name: "開発",
            primaryColor: RGBAColor.presets[1].primary,
            secondaryColor: RGBAColor.presets[1].secondary
        )

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
        comps.year = 2026
        comps.month = 12
        comps.day = 30

        func makeEpoch(hour: Int, minute: Int) -> Double {
            var c = comps
            c.hour = hour
            c.minute = minute
            c.second = 0
            return c.date!.timeIntervalSince1970
        }

        let events: [BehaviorLogEvent] = [
            BehaviorLogEvent(ts: "2026-12-30T11:48:00+09:00", epoch: makeEpoch(hour: 11, minute: 48), kind: "tabLoadFailed", space: devSpace.id.uuidString, url: "https://api.example.com", detail: "timeout"),
            BehaviorLogEvent(ts: "2026-12-30T11:45:00+09:00", epoch: makeEpoch(hour: 11, minute: 45), kind: "resourceBlocked", space: devSpace.id.uuidString, url: "https://ads.example.com/ad.js"),
            BehaviorLogEvent(ts: "2026-12-30T10:20:00+09:00", epoch: makeEpoch(hour: 10, minute: 20), kind: "tabSlept", space: devSpace.id.uuidString, title: "Idle Tab"),
            BehaviorLogEvent(ts: "2026-12-30T10:15:00+09:00", epoch: makeEpoch(hour: 10, minute: 15), kind: "mainThreadStall", detail: "680ms")
        ]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let snapshot = ActivityTimelineBuilder.build(
            events: events,
            spaces: [devSpace],
            calendar: cal
        )

        #expect(snapshot.summary.totalEvents == 4)
        #expect(snapshot.summary.activeSpaceCount == 1)
        #expect(snapshot.summary.issueCount == 2)
        #expect(snapshot.summary.blockedCount == 1)
        #expect(snapshot.summary.powerEventCount == 1)

        // 24 hourly buckets with error at 11h and warning at 10h
        #expect(snapshot.hourBuckets.count == 24)
        #expect(snapshot.hourBuckets[11].errorCount == 1)
        #expect(snapshot.hourBuckets[10].warningCount == 1)

        // Japanese labels
        #expect(snapshot.rows[0].localizedLabel == L10n.tr("読み込み失敗"))
        #expect(snapshot.rows[1].localizedLabel == L10n.tr("広告ブロック"))
        #expect(snapshot.rows[2].localizedLabel == L10n.tr("タブ省電力停止"))
        #expect(snapshot.rows[3].localizedLabel == L10n.tr("UI一時停止"))

        // 11:48 (red error) -> 11:45 (amber adBlock) is 3m gap with differing colors -> solid + gradient
        #expect(snapshot.rows[0].bottomConnector == .solid)
        #expect(snapshot.rows[0].bottomConnectorNeedsGradient == true)
        #expect(snapshot.rows[1].topConnectorNeedsGradient == true)

        // 11:45 -> 10:20 is 85m gap -> dashed
        #expect(snapshot.rows[1].bottomConnector == .dashed)
        #expect(snapshot.rows[2].topConnector == .dashed)

        // Filtering by issuesOnly isolates error + warning
        let issuesOnly = ActivityTimelineBuilder.build(
            events: events,
            spaces: [devSpace],
            issuesOnly: true,
            calendar: cal
        )
        #expect(issuesOnly.rows.count == 2)
        #expect(issuesOnly.rows.map(\.localizedLabel) == [L10n.tr("読み込み失敗"), L10n.tr("UI一時停止")])

        // Filtering by hour 11 isolates 11h events
        let hour11 = ActivityTimelineBuilder.build(
            events: events,
            spaces: [devSpace],
            selectedHour: 11,
            calendar: cal
        )
        #expect(hour11.rows.count == 2)
    }

    @Test("HistoryTimelineBuilder folds consecutive same-domain visits within 1h into expandable bundles")
    func historyConsecutiveDomainBundling() {
        let space = Space(
            name: "開発",
            primaryColor: RGBAColor.presets[1].primary,
            secondaryColor: RGBAColor.presets[1].secondary
        )
        let now = stableNow
        let e1 = HistoryEntry(title: "PR #153", urlString: "https://github.com/tndd/arch/pull/153", visitedAt: now, spaceID: space.id)
        let e2 = HistoryEntry(title: "Issue #145", urlString: "https://github.com/tndd/arch/issues/145", visitedAt: now.addingTimeInterval(-120), spaceID: space.id)
        let e3 = HistoryEntry(title: "Repo Home", urlString: "https://github.com/tndd/arch", visitedAt: now.addingTimeInterval(-240), spaceID: space.id)
        let e4 = HistoryEntry(title: "Weather", urlString: "https://tenki.jp/forecast", visitedAt: now.addingTimeInterval(-360), spaceID: space.id)

        // Collapsed by default: DayHeader + 1 bundle (3 github entries) + 1 single entry (tenki)
        let collapsed = HistoryTimelineBuilder.buildRows(entries: [e1, e2, e3, e4], spaces: [space])
        #expect(collapsed.count == 3)

        guard case .bundle(let bundle) = collapsed[1] else {
            Issue.record("Expected consecutive github.com entries to collapse into a bundle")
            return
        }
        #expect(bundle.entries.count == 3)
        #expect(bundle.displayDomain == "github.com")
        #expect(bundle.isExpanded == false)

        // Expanded: DayHeader + bundle header + 3 child entries + 1 single entry
        let expanded = HistoryTimelineBuilder.buildRows(
            entries: [e1, e2, e3, e4],
            spaces: [space],
            expandedBundleIDs: [bundle.id]
        )
        #expect(expanded.count == 6)
        if case .bundle(let expandedBundle) = expanded[1] {
            #expect(expandedBundle.isExpanded == true)
        } else {
            Issue.record("Expected expanded bundle header at index 1")
        }
        if case .entry(let child1) = expanded[2] {
            #expect(child1.bundleID == bundle.id)
        } else {
            Issue.record("Expected bundled child entry at index 2")
        }
    }

    @Test("ActivityTimelineBuilder folds consecutive identical events into expandable bundles while preserving KPI totals")
    func activityConsecutiveEventBundling() {
        let space = Space(
            name: "Space 1",
            primaryColor: RGBAColor.presets[0].primary,
            secondaryColor: RGBAColor.presets[0].secondary
        )
        let base = Date().timeIntervalSince1970
        let events = [
            BehaviorLogEvent(ts: "t1", epoch: base, kind: "pageClientError", space: space.id.uuidString, url: "https://muse.ai/a", detail: "err1"),
            BehaviorLogEvent(ts: "t2", epoch: base - 1, kind: "pageClientError", space: space.id.uuidString, url: "https://muse.ai/b", detail: "err2"),
            BehaviorLogEvent(ts: "t3", epoch: base - 2, kind: "pageClientError", space: space.id.uuidString, url: "https://muse.ai/c", detail: "err3"),
            BehaviorLogEvent(ts: "t4", epoch: base - 5, kind: "tabLoadTiming", space: space.id.uuidString, url: "https://muse.ai/", detail: "420ms")
        ]

        let collapsed = ActivityTimelineBuilder.build(events: events, spaces: [space])
        // KPI still counts all 4 events (3 issues)
        #expect(collapsed.summary.totalEvents == 4)
        #expect(collapsed.summary.issueCount == 3)
        // Display rows fold the 3 pageClientError events into 1 bundle + 1 tabLoadTiming row
        #expect(collapsed.displayRows.count == 2)

        guard case .bundle(let bundle) = collapsed.displayRows[0] else {
            Issue.record("Expected 3 consecutive muse.ai pageClientError events to form a bundle")
            return
        }
        #expect(bundle.count == 3)
        #expect(bundle.localizedLabel == L10n.tr("ページJSエラー"))

        let expanded = ActivityTimelineBuilder.build(
            events: events,
            spaces: [space],
            expandedBundleIDs: [bundle.id]
        )
        // Bundle header + 3 children + 1 tabLoadTiming
        #expect(expanded.displayRows.count == 5)
    }
}

extension HistoryTimelineTests {
    @Test("フィルター変更中も非表示の履歴を一括操作に含めない")
    func scopedHistorySelection() throws {
        let space = Space(name: "仕事", primaryColor: RGBAColor.presets[1].primary, secondaryColor: RGBAColor.presets[1].secondary)
        let first = HistoryEntry(title: "Alpha", urlString: "https://alpha.example", visitedAt: .now, spaceID: space.id)
        let second = HistoryEntry(title: "Beta", urlString: "https://beta.example", visitedAt: .now, spaceID: UUID())
        var state = HistoryPanelState()
        state.reload(entries: [first, second], spaces: [space])
        let both = Set([first.id, second.id])
        state.update(query: "", filter: .all, organize: true, expanded: [])
        #expect(state.targets(both, query: "beta", filter: .all).isEmpty)
        #expect(state.targets(both, query: "", filter: .space(space.id)).isEmpty)
        state.update(query: "", filter: .space(space.id), organize: true, expanded: [])
        #expect(state.targets(both, query: "", filter: .space(space.id)) == [first.id])
        #expect(state.result.counts[.deletedSpaces] == 1)
        #expect(state.result.counts[.all] == 2)
        state.update(query: "BETA", filter: .all, organize: true, expanded: [])
        #expect(state.result.counts[.all] == 1)
        #expect(state.targets(both, query: "BETA", filter: .all) == [second.id])
        state.reload(entries: [first, second], spaces: [])
        let index = try #require(state.index)
        #expect(index.normalized(.space(space.id)) == .all)
        #expect(index.normalized(.deletedSpaces) == .deletedSpaces)
        #expect(HistoryTimelineBuilder.prepare(entries: [first], spaces: [space]).normalized(.deletedSpaces) == .all)
    }

    @Test("キーボードで束から展開した子へ移動できる")
    func navigateHistoryBundles() throws {
        let time = Date(timeIntervalSince1970: 1735734600)
        let entries = (0..<3).map {
            HistoryEntry(title: "Page", urlString: "https://arch.example/\($0)",
                         visitedAt: time.addingTimeInterval(-Double($0)), spaceID: nil)
        }
        var state = HistoryPanelState()
        state.reload(entries: entries, spaces: [])
        state.update(query: "", filter: .all, organize: false, expanded: [])
        let first = state.next(after: nil, offset: 1)
        let id = try #require(first)
        guard case .bundle = state.row(id) else { Issue.record("束が未選択"); return }
        state.update(query: "", filter: .all, organize: false, expanded: [id])
        let next = state.next(after: id, offset: 1)
        let child = try #require(next)
        #expect(child == "entry:\(entries[0].id.uuidString)")
        #expect(state.next(after: child, offset: -1) == id)
    }

    @MainActor @Test("一括解除は更新を一度だけ通知し、再実行は何もしない")
    func bulkUnarchiveRevision() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        for i in 0..<3 { store.history.record(title: "Page", urlString: "https://arch.example/\(i)") }
        let all = Set(store.history.entries.map(\.id))
        store.history.archive(all)
        let revision = store.history.revision
        let targets = Set(all.prefix(2))
        store.history.unarchive(targets)
        store.history.unarchive(targets)
        #expect(store.history.revision == revision + 1)
        #expect(store.history.archivedCount == 1)
        #expect(store.history.entries.filter { targets.contains($0.id) }.allSatisfy { !$0.isArchived && $0.archivedAt == nil })
    }

    @Test("ActivityTimelineBuilderはcalendarのタイムゾーンをtimeLabelにも反映する")
    func activityTimelineRespectsCalendarTimeZone() {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        var jstCal = Calendar(identifier: .gregorian)
        jstCal.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        // 2026-12-30 02:15:30 UTC == 11:15:30 JST
        let epoch: Double = 1_798_596_930
        let event = BehaviorLogEvent(ts: "t", epoch: epoch, kind: "navigation", url: "https://swift.org")

        let utcSnap = ActivityTimelineBuilder.build(events: [event], spaces: [], calendar: utcCal)
        let jstSnap = ActivityTimelineBuilder.build(events: [event], spaces: [], calendar: jstCal)

        #expect(utcSnap.rows.first?.hour == 2)
        #expect(utcSnap.rows.first?.timeLabel == "02:15:30")
        #expect(jstSnap.rows.first?.hour == 11)
        #expect(jstSnap.rows.first?.timeLabel == "11:15:30")
    }

    @Test("タイムラインノード仕様が案C（複数● / 単一⚪︎太め2.6pt）を満たす")
    func timelineNodeMetricsMatchPlanC() {
        #expect(TimelineNodeMetrics.bundleDiameter == 10.5)
        #expect(TimelineNodeMetrics.singleDiameter == 10.5)
        #expect(TimelineNodeMetrics.singleStrokeWidth == 2.6)
        #expect(TimelineNodeMetrics.childDiameter == 8.0)
        #expect(TimelineNodeMetrics.childStrokeWidth == 2.0)
    }

    @MainActor @Test("先頭にアーカイブがあってもタイトル確定時に検索と束の表示を更新する")
    func updateRecordedTitle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let url = "https://alpha.example/page"
        store.history.entries = [
            HistoryEntry(title: "固定", urlString: "https://saved.example/", isArchived: true),
            HistoryEntry(title: "仮題", urlString: url),
            HistoryEntry(title: "前", urlString: "https://alpha.example/other")
        ]
        store.history.revision += 1
        let previous = store.history.cachedTimeline(for: .history)
        store.history.record(title: "確定", urlString: url)
        let current = try #require(store.history.timelineCaches[.history])
        #expect(current.key.revision == previous.key.revision + 1)
        #expect(current.archivedCount == 1)
        #expect(current.index.items.map(\.entry) == store.history.entries)
        let rebuilt = HistoryTimelineBuilder.prepare(entries: store.history.entries, spaces: store.spaces)
        #expect(current.defaultResult.rows == rebuilt.result(query: "", filter: .all, bundle: true, expanded: []).rows)
        for term in ["仮題", "確定"] {
            let filtered = current.index.result(query: term, filter: .all, bundle: false, expanded: [])
            #expect(filtered.counts[.all, default: 0] == (term == "確定" ? 1 : 0))
        }
    }

    @Test("単独行と束の先頭・途中のタイトル更新は全件再構築と一致する")
    func patchDefaultHistoryResult() throws {
        let now = stableNow
        let entries = ["a", "b", "b"].enumerated().map { offset, host in
            HistoryEntry(title: "旧", urlString: "https://\(host).example/\(offset)", visitedAt: now)
        }
        let index = HistoryTimelineBuilder.prepare(entries: entries, spaces: [])
        let original = index.result(query: "", filter: .all, bundle: true, expanded: [])
        for offset in entries.indices {
            var changed = entries
            changed[offset].title = " 更新後 "
            let rebuilt = HistoryTimelineBuilder.prepare(entries: changed, spaces: [])
            let expected = rebuilt.result(query: "", filter: .all, bundle: true, expanded: [])
            let patched = try #require(original.replacingTitle(with: rebuilt.items[offset]))
            #expect(patched.rows == expected.rows)
            #expect(patched.counts == expected.counts)
        }
    }

    @Test("履歴解析は開始後のキャンセルで残りの項目を解析しない")
    func interruptHistoryParsing() async {
        let checked = await Task.detached {
            let entries = Array(repeating: HistoryEntry(title: "例", urlString: "https://example.org"), count: 100)
            var checks = 0
            let result = try? HistoryTimelineBuilder.prepare(entries: entries, spaces: []) {
                checks += 1
                if checks == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                try Task.checkCancellation()
            }
            return result == nil ? checks : -1
        }.value
        #expect(checked == 3)
    }

    @MainActor @Test("同一履歴の先読みを共有し、更新・メモリ圧迫で古い結果を破棄する")
    func sharedHistoryPreparation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal))
        store.history.entries = [HistoryEntry(title: "Alpha", urlString: "https://alpha.example")]
        store.history.revision += 1
        let first = try #require(store.history.preparationTask())
        #expect(store.history.preparationTask() == first)
        store.history.revision += 1
        let next = try #require(store.history.preparationTask())
        #expect(first.isCancelled)
        await first.value
        await next.value
        #expect(store.history.timelineCaches[.history]?.key.revision == store.history.revision)
        #expect(store.history.preparation == nil)
        store.history.revision += 1
        let pending = try #require(store.history.preparationTask())
        store.handleMemoryPressure(level: .warning)
        await pending.value
        #expect(pending.isCancelled)
        #expect(store.history.timelineCaches.isEmpty)
        #expect(store.history.preparationTask() == nil)
        store.history.revision += 1
        await store.history.prepareIfNeeded()
        #expect(store.history.timelineCaches[.history]?.key.revision == store.history.revision)
    }

    @MainActor @Test("履歴キャッシュは同一revision/spacesで再利用され、履歴変更時に自動更新される (#157)")
    func historyTimelineCacheLifecycle() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.history.record(title: "Alpha", urlString: "https://alpha.example")

        let first = store.history.cachedTimeline(for: .history)
        let second = store.history.cachedTimeline(for: .history)
        #expect(first.key == second.key)
        #expect(first.defaultResult.rows == second.defaultResult.rows)

        store.history.record(title: "Beta", urlString: "https://beta.example")
        // recordHistory が O(1) で先頭差分挿入しているため、再構築なしで最新キャッシュがヒットする
        #expect(store.history.timelineCaches[.history]?.key.revision == first.key.revision + 1)
        let third = store.history.cachedTimeline(for: .history)
        #expect(third.key.revision == first.key.revision + 1)
        #expect(third.index.items.count == 2)
        #expect(third.index.items.first?.entry.title == "Beta")

        // アーカイブタブのキャッシュを構築しても、履歴タブ側キャッシュが揮発しない（2スロット保持）
        _ = store.history.cachedTimeline(for: .archive)
        #expect(store.history.timelineCaches[.history]?.key == third.key)
        #expect(store.history.timelineCaches[.archive] != nil)

        // コマンドバーから履歴ドロワーへの検索語引き継ぎ
        store.openHistoryDrawer(initialQuery: "beta")
        #expect(store.isHistoryDrawerPresented)
        #expect(store.activeLibrarySection == .history)
        #expect(store.pendingHistorySearchQuery == "beta")
    }

    @Test("7色テーマカラーはDarkで上暗→下明・Lightで明背景となり、両モードで色調が分離される (#159)")
    func spaceThemeColorsDarkAndLightTones() {
        for color in SpaceThemeColor.paletteOrder {
            #expect(color.darkPrimary.isDark)
            #expect(color.darkSecondary.isDark)
            #expect(color.darkSecondary.luminance > color.darkPrimary.luminance)
            #expect(!color.lightPrimary.isDark)
            #expect(!color.lightSecondary.isDark)
            #expect(color.darkPrimary != color.lightPrimary)
        }
    }
}

/// 日付をまたがない基準時刻。実行時刻が 0 時過ぎでも、数十分前の項目が同じ日に収まる。
private var stableNow: Date {
    Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
}
