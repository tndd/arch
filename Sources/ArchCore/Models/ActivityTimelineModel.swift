import Foundation

public enum ActivityCategory: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case network
    case adBlock
    case performance
    case power
    case browsing
    case system

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .network:     return L10n.tr("通信・読込")
        case .adBlock:     return L10n.tr("広告ブロック")
        case .performance: return L10n.tr("重さ・異常")
        case .power:       return L10n.tr("省電力・音声")
        case .browsing:    return L10n.tr("タブ・移動")
        case .system:      return L10n.tr("システム")
        }
    }

    public var accentColor: RGBAColor {
        switch self {
        case .network:     return RGBAColor(red: 0.42, green: 0.68, blue: 0.99)
        case .adBlock:     return RGBAColor(red: 0.98, green: 0.74, blue: 0.28)
        case .performance: return RGBAColor(red: 0.97, green: 0.46, blue: 0.46)
        case .power:       return RGBAColor(red: 0.28, green: 0.84, blue: 0.62)
        case .browsing:    return RGBAColor(red: 0.54, green: 0.72, blue: 1.00)
        case .system:      return RGBAColor(red: 0.74, green: 0.56, blue: 0.97)
        }
    }
}

public enum ActivitySeverity: Equatable, Hashable, Sendable {
    case normal
    case warning
    case error

    public var accentColor: RGBAColor? {
        switch self {
        case .normal:  return nil
        case .warning: return RGBAColor(red: 0.98, green: 0.75, blue: 0.24)
        case .error:   return RGBAColor(red: 0.97, green: 0.44, blue: 0.44)
        }
    }
}

public enum ActivityEventCatalog {
    public static func category(for kind: String) -> ActivityCategory {
        if kind.hasPrefix("spi") { return .network }
        switch kind {
        case "resourceBlocked":
            return .adBlock
        case "resourceResponse", "responseTiming", "tabLoadTiming", "tabLoadFailed",
             "downloadStarted", "downloadCompleted", "downloadFailed":
            return .network
        case "mainThreadStall", "mainThreadHang", "webProcessTerminated", "pageClientError":
            return .performance
        case "powerDecision", "powerProfileChanged", "tabSlept",
             "audioStarted", "audioStopped", "sleepDisablerAcquired", "sleepDisablerReleased",
             "tabMuted", "tabUnmuted":
            return .power
        case "navigation", "tabOpened", "tabShown", "tabHidden",
             "tabWebViewAttached", "tabWebViewDetached",
             "spaceSwitched", "spaceCreated", "spaceArchived", "spaceRestored", "spaceDeleted",
             "printPage":
            return .browsing
        default:
            return .system
        }
    }

    public static func severity(for event: BehaviorLogEvent) -> ActivitySeverity {
        switch event.kind {
        case "tabLoadFailed", "webProcessTerminated", "downloadFailed", "mainThreadHang":
            return .error
        case "mainThreadStall", "pageClientError":
            return .warning
        default:
            if event.kind.hasPrefix("spi"),
               let detail = event.detail?.lowercased(),
               detail.contains("fail") || detail.contains("error") || detail.contains("crash") {
                return .warning
            }
            return .normal
        }
    }

    public static func localizedLabel(for kind: String) -> String {
        switch kind {
        case "tabLoadFailed":          return L10n.tr("読み込み失敗")
        case "webProcessTerminated":   return L10n.tr("ページ異常終了")
        case "pageClientError":        return L10n.tr("ページJSエラー")
        case "mainThreadStall":        return L10n.tr("UI一時停止")
        case "mainThreadHang":         return L10n.tr("UIフリーズ")
        case "resourceBlocked":        return L10n.tr("広告ブロック")
        case "resourceResponse":       return L10n.tr("リソース応答")
        case "responseTiming":         return L10n.tr("通信計測")
        case "tabLoadTiming":          return L10n.tr("読込時間")
        case "powerDecision":          return L10n.tr("省電力判定")
        case "powerProfileChanged":    return L10n.tr("電力モード変更")
        case "tabSlept":               return L10n.tr("タブ省電力停止")
        case "audioStarted":           return L10n.tr("音声再生開始")
        case "audioStopped":           return L10n.tr("音声再生停止")
        case "sleepDisablerAcquired":  return L10n.tr("スリープ抑止")
        case "sleepDisablerReleased":  return L10n.tr("抑止解除")
        case "tabMuted":               return L10n.tr("タブミュート")
        case "tabUnmuted":             return L10n.tr("ミュート解除")
        case "navigation":             return L10n.tr("ページ移動")
        case "tabOpened":              return L10n.tr("タブを開く")
        case "tabShown":               return L10n.tr("タブ切替")
        case "tabHidden":              return L10n.tr("タブ非表示")
        case "tabWebViewAttached":     return L10n.tr("WebView接続")
        case "tabWebViewDetached":     return L10n.tr("WebView解放")
        case "spaceSwitched":          return L10n.tr("スペース切替")
        case "spaceCreated":           return L10n.tr("スペース作成")
        case "spaceArchived":          return L10n.tr("スペース保管")
        case "spaceRestored":          return L10n.tr("スペース復元")
        case "spaceDeleted":           return L10n.tr("スペース削除")
        case "downloadStarted":        return L10n.tr("DL開始")
        case "downloadCompleted":      return L10n.tr("DL完了")
        case "downloadFailed":         return L10n.tr("DL失敗")
        case "printPage":              return L10n.tr("ページ印刷")
        case "appLaunched":            return L10n.tr("アプリ起動")
        case "appDidBecomeActive":     return L10n.tr("アプリ復帰")
        case "appWillResignActive":    return L10n.tr("非アクティブ")
        case "appTerminating":         return L10n.tr("アプリ終了")
        case "windowVisible":          return L10n.tr("ウィンドウ表示")
        case "windowOccluded":         return L10n.tr("ウィンドウ隠蔽")
        case "windowClosed":           return L10n.tr("ウィンドウ終了")
        case "screensDidSleep":        return L10n.tr("画面スリープ")
        case "screensDidWake":         return L10n.tr("画面復帰")
        case "systemWillSleep":        return L10n.tr("Macスリープ")
        case "systemDidWake":          return L10n.tr("Mac復帰")
        case "sessionDidResignActive": return L10n.tr("セッション離脱")
        case "sessionDidBecomeActive": return L10n.tr("セッション復帰")
        default:
            if kind.hasPrefix("spi") { return L10n.tr("SPI診断") }
            return kind
        }
    }
}

/// Fixed 4-card KPI summary for the top of the Activity drawer (#145).
public struct ActivityDashboardSummary: Equatable, Sendable {
    public let totalEvents: Int
    public let activeSpaceCount: Int
    public let issueCount: Int
    public let topIssueHint: String
    public let blockedCount: Int
    public let blockedHint: String
    public let powerEventCount: Int
    public let powerHint: String
}

public struct ActivityHourBucket: Identifiable, Equatable, Sendable {
    public var id: Int { hour }
    public let hour: Int
    public let totalCount: Int
    public let errorCount: Int
    public let warningCount: Int

    public var barColor: RGBAColor {
        if errorCount > 0 {
            return RGBAColor(red: 0.97, green: 0.44, blue: 0.44)
        }
        if warningCount > 0 {
            return RGBAColor(red: 0.98, green: 0.75, blue: 0.24)
        }
        if totalCount > 0 {
            return RGBAColor(red: 0.38, green: 0.65, blue: 0.98)
        }
        return RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)
    }
}

/// Google Inbox-style bundle grouping 2+ consecutive identical Activity events on the same host/target (#145).
public struct ActivityTimelineBundleItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let count: Int
    public let latestTimeLabel: String
    public let timeRangeLabel: String
    public let localizedLabel: String
    public let category: ActivityCategory
    public let severity: ActivitySeverity
    public let summaryText: String
    public let spaceBadge: HistorySpaceBadge?
    public let nodeColor: RGBAColor
    public let isExpanded: Bool
    public let cardPosition: HistoryCardPosition
    public let topConnector: HistoryTimelineConnectorStyle
    public let bottomConnector: HistoryTimelineConnectorStyle
    public let topConnectorColor: RGBAColor
    public let bottomConnectorColor: RGBAColor
    public let topConnectorNeedsGradient: Bool
    public let bottomConnectorNeedsGradient: Bool
}

public struct ActivityTimelineRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let event: BehaviorLogEvent
    public let date: Date
    public let hour: Int
    public let timeLabel: String
    public let localizedLabel: String
    public let category: ActivityCategory
    public let severity: ActivitySeverity
    public let summaryText: String
    public let detailText: String?
    public let spaceBadge: HistorySpaceBadge?
    public let nodeColor: RGBAColor
    public let bundleID: String?
    public let cardPosition: HistoryCardPosition
    public let topConnector: HistoryTimelineConnectorStyle
    public let bottomConnector: HistoryTimelineConnectorStyle
    public let topConnectorColor: RGBAColor
    public let bottomConnectorColor: RGBAColor
    public let topConnectorNeedsGradient: Bool
    public let bottomConnectorNeedsGradient: Bool
}

public enum ActivityTimelineDisplayRow: Identifiable, Equatable, Sendable {
    case bundle(ActivityTimelineBundleItem)
    case entry(ActivityTimelineRow)

    public var id: String {
        switch self {
        case .bundle(let b): return b.id
        case .entry(let r):  return r.id
        }
    }
}

public struct ActivityTimelineSnapshot: Equatable, Sendable {
    public let summary: ActivityDashboardSummary
    public let hourBuckets: [ActivityHourBucket]
    /// Flat unbundled rows (filtered) for statistics/tests.
    public let rows: [ActivityTimelineRow]
    /// Display rows with consecutive identical events folded into expandable Google Inbox-style bundles.
    public let displayRows: [ActivityTimelineDisplayRow]
}

public enum ActivityTimelineBuilder {
    public static let dashedGapThreshold: TimeInterval = HistoryTimelineBuilder.dashedGapThreshold

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public static func build(
        events: [BehaviorLogEvent],
        spaces: [Space],
        categoryFilter: ActivityCategory? = nil,
        spaceFilter: HistorySpaceFilter = .all,
        selectedHour: Int? = nil,
        issuesOnly: Bool = false,
        query: String = "",
        bundleConsecutiveEvents: Bool = true,
        expandedBundleIDs: Set<String> = [],
        calendar: Calendar = .current
    ) -> ActivityTimelineSnapshot {
        let activeTimeFormatter: DateFormatter
        if calendar.timeZone == TimeZone.current && calendar.identifier == Calendar.current.identifier {
            activeTimeFormatter = timeFormatter
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm:ss"
            activeTimeFormatter = f
        }

        let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })

        struct ParsedEvent {
            let index: Int
            let event: BehaviorLogEvent
            let date: Date
            let hour: Int
            let timeLabel: String
            let label: String
            let category: ActivityCategory
            let severity: ActivitySeverity
            let summaryText: String
            let groupingTarget: String
            let detailText: String?
            let spaceID: UUID?
            let spaceBadge: HistorySpaceBadge?
            let nodeColor: RGBAColor
        }

        // 1. Parse all events once for day-wide KPI summary & 24-hour density bar.
        var parsedAll: [ParsedEvent] = []
        parsedAll.reserveCapacity(events.count)

        var hourTotals = Array(repeating: 0, count: 24)
        var hourErrors = Array(repeating: 0, count: 24)
        var hourWarnings = Array(repeating: 0, count: 24)
        var uniqueSpaceIDs: Set<UUID> = []
        var issueCount = 0
        var issueLabelCounts: [String: Int] = [:]
        var blockedCount = 0
        var blockedHosts: Set<String> = []
        var powerCount = 0
        var audibleProtectCount = 0

        for (idx, event) in events.enumerated() {
            let date = Date(timeIntervalSince1970: event.epoch)
            let hour = min(23, max(0, calendar.component(.hour, from: date)))
            let category = ActivityEventCatalog.category(for: event.kind)
            let severity = ActivityEventCatalog.severity(for: event)
            let label = ActivityEventCatalog.localizedLabel(for: event.kind)

            let parsedSpaceID = event.space.flatMap(UUID.init(uuidString:))
            let badge: HistorySpaceBadge?
            if let sid = parsedSpaceID {
                uniqueSpaceIDs.insert(sid)
                badge = HistorySpaceBadge.resolve(spaceID: sid, spacesByID: spacesByID)
            } else {
                badge = nil
            }

            hourTotals[hour] += 1
            if severity == .error {
                hourErrors[hour] += 1
                issueCount += 1
                issueLabelCounts[label, default: 0] += 1
            } else if severity == .warning {
                hourWarnings[hour] += 1
                issueCount += 1
                issueLabelCounts[label, default: 0] += 1
            }

            let parsedHost = event.url.flatMap { URLResolver.host(for: URL(string: $0)) }
            if event.kind == "resourceBlocked" {
                blockedCount += 1
                if let host = parsedHost {
                    blockedHosts.insert(host)
                }
            }

            if event.kind == "tabSlept" || event.kind == "powerDecision" {
                powerCount += 1
                if let d = event.detail?.lowercased(), d.contains("audible") {
                    audibleProtectCount += 1
                }
            } else if event.kind == "audioStarted" {
                audibleProtectCount += 1
            }

            let summary = [event.title, event.url, event.detail]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? label

            let detail = [event.detail, event.url]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0 != summary }

            let groupingTarget = (parsedHost ?? summary).lowercased()
            let nodeColor = severity.accentColor ?? category.accentColor

            parsedAll.append(ParsedEvent(
                index: idx,
                event: event,
                date: date,
                hour: hour,
                timeLabel: activeTimeFormatter.string(from: date),
                label: label,
                category: category,
                severity: severity,
                summaryText: summary,
                groupingTarget: groupingTarget,
                detailText: detail,
                spaceID: parsedSpaceID,
                spaceBadge: badge,
                nodeColor: nodeColor
            ))
        }

        let topIssueHint: String
        if issueCount == 0 {
            topIssueHint = L10n.tr("異常なし")
        } else if let top = issueLabelCounts.max(by: { $0.value < $1.value }) {
            topIssueHint = L10n.tr("\(top.key) \(top.value)件")
        } else {
            topIssueHint = L10n.tr("要確認")
        }

        let blockedHint = blockedHosts.isEmpty
            ? (blockedCount == 0 ? L10n.tr("遮断なし") : L10n.tr("フィルター稼働中"))
            : L10n.tr("\(blockedHosts.count) ドメイン")

        let powerHint = audibleProtectCount > 0
            ? L10n.tr("音声保護 \(audibleProtectCount)件")
            : (powerCount > 0 ? L10n.tr("自動スリープ稼働") : L10n.tr("待機中"))

        let summary = ActivityDashboardSummary(
            totalEvents: events.count,
            activeSpaceCount: uniqueSpaceIDs.count,
            issueCount: issueCount,
            topIssueHint: topIssueHint,
            blockedCount: blockedCount,
            blockedHint: blockedHint,
            powerEventCount: powerCount,
            powerHint: powerHint
        )

        let hourBuckets = (0..<24).map { h in
            ActivityHourBucket(
                hour: h,
                totalCount: hourTotals[h],
                errorCount: hourErrors[h],
                warningCount: hourWarnings[h]
            )
        }

        // 2. Filter events.
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = parsedAll.filter { item in
            if issuesOnly && item.severity == .normal { return false }
            if let categoryFilter, item.category != categoryFilter { return false }
            if let selectedHour, item.hour != selectedHour { return false }
            switch spaceFilter {
            case .all:
                break
            case .space(let sid):
                guard item.spaceID == sid else { return false }
            case .deletedSpaces:
                guard item.spaceBadge?.isDeletedSpace == true else { return false }
            }
            if !trimmedQuery.isEmpty {
                let haystacks = [
                    item.label,
                    item.event.kind,
                    item.summaryText,
                    item.detailText ?? "",
                    item.event.url ?? "",
                    item.spaceBadge?.name ?? ""
                ]
                if !haystacks.contains(where: { $0.lowercased().contains(trimmedQuery) }) {
                    return false
                }
            }
            return true
        }

        // 3. Build flat rows (unbundled).
        let flatCount = filtered.count
        var flatRows: [ActivityTimelineRow] = []
        flatRows.reserveCapacity(flatCount)
        for (idx, item) in filtered.enumerated() {
            let isFirst = idx == 0
            let isLast = idx == flatCount - 1
            let pos: HistoryCardPosition = flatCount == 1 ? .single : (isFirst ? .first : (isLast ? .last : .middle))

            let topConnector: HistoryTimelineConnectorStyle
            let topColor: RGBAColor
            let topGrad: Bool
            if !isFirst {
                let above = filtered[idx - 1]
                let delta = abs(above.date.timeIntervalSince(item.date))
                if delta >= dashedGapThreshold {
                    topConnector = .dashed
                    topColor = HistorySpaceBadge.deletedGray
                    topGrad = false
                } else {
                    topConnector = .solid
                    topColor = above.nodeColor
                    topGrad = above.nodeColor != item.nodeColor
                }
            } else {
                topConnector = .none
                topColor = item.nodeColor
                topGrad = false
            }

            let bottomConnector: HistoryTimelineConnectorStyle
            let bottomColor: RGBAColor
            let bottomGrad: Bool
            if !isLast {
                let below = filtered[idx + 1]
                let delta = abs(item.date.timeIntervalSince(below.date))
                if delta >= dashedGapThreshold {
                    bottomConnector = .dashed
                    bottomColor = HistorySpaceBadge.deletedGray
                    bottomGrad = false
                } else {
                    bottomConnector = .solid
                    bottomColor = below.nodeColor
                    bottomGrad = below.nodeColor != item.nodeColor
                }
            } else {
                bottomConnector = .none
                bottomColor = item.nodeColor
                bottomGrad = false
            }

            flatRows.append(ActivityTimelineRow(
                id: "\(item.index)-\(item.event.ts)",
                event: item.event,
                date: item.date,
                hour: item.hour,
                timeLabel: item.timeLabel,
                localizedLabel: item.label,
                category: item.category,
                severity: item.severity,
                summaryText: item.summaryText,
                detailText: item.detailText,
                spaceBadge: item.spaceBadge,
                nodeColor: item.nodeColor,
                bundleID: nil,
                cardPosition: pos,
                topConnector: topConnector,
                bottomConnector: bottomConnector,
                topConnectorColor: topColor,
                bottomConnectorColor: bottomColor,
                topConnectorNeedsGradient: topGrad,
                bottomConnectorNeedsGradient: bottomGrad
            ))
        }

        // 4. Build displayRows with Google Inbox-style consecutive event bundling.
        enum DisplayUnit {
            case bundle(id: String, items: [ParsedEvent], isExpanded: Bool)
            case entry(item: ParsedEvent, bundleID: String?)

            var anchorDateTop: Date {
                switch self {
                case .bundle(_, let items, _): return items.first!.date
                case .entry(let item, _):      return item.date
                }
            }

            var anchorDateBottom: Date {
                switch self {
                case .bundle(_, let items, let isExpanded):
                    return isExpanded ? items.first!.date : items.last!.date
                case .entry(let item, _):
                    return item.date
                }
            }

            var nodeColor: RGBAColor {
                switch self {
                case .bundle(_, let items, _): return items.first!.nodeColor
                case .entry(let item, _):      return item.nodeColor
                }
            }
        }

        var units: [DisplayUnit] = []
        if !bundleConsecutiveEvents {
            units = filtered.map { .entry(item: $0, bundleID: nil) }
        } else {
            var idx = 0
            while idx < filtered.count {
                let start = filtered[idx]
                var end = idx + 1
                while end < filtered.count {
                    let prev = filtered[end - 1]
                    let candidate = filtered[end]
                    let sameKind = candidate.event.kind == start.event.kind
                    let sameTarget = candidate.groupingTarget == start.groupingTarget
                    let sameSpace = candidate.spaceID == start.spaceID
                    let withinGapThreshold = abs(prev.date.timeIntervalSince(candidate.date)) < dashedGapThreshold
                    if sameKind && sameTarget && sameSpace && withinGapThreshold {
                        end += 1
                    } else {
                        break
                    }
                }

                let run = Array(filtered[idx..<end])
                if run.count >= 2 {
                    let bundleID = "act-bundle:\(run[0].index)-\(run[0].event.ts)"
                    let isExpanded = expandedBundleIDs.contains(bundleID)
                    units.append(.bundle(id: bundleID, items: run, isExpanded: isExpanded))
                    if isExpanded {
                        for child in run {
                            units.append(.entry(item: child, bundleID: bundleID))
                        }
                    }
                } else {
                    units.append(.entry(item: start, bundleID: nil))
                }
                idx = end
            }
        }

        let unitCount = units.count
        var displayRows: [ActivityTimelineDisplayRow] = []
        displayRows.reserveCapacity(unitCount)

        for (uIdx, unit) in units.enumerated() {
            let isFirst = uIdx == 0
            let isLast = uIdx == unitCount - 1
            let pos: HistoryCardPosition = unitCount == 1 ? .single : (isFirst ? .first : (isLast ? .last : .middle))
            let selfColor = unit.nodeColor

            let topConnector: HistoryTimelineConnectorStyle
            let topColor: RGBAColor
            let topGrad: Bool
            if !isFirst {
                let above = units[uIdx - 1]
                let delta = abs(above.anchorDateBottom.timeIntervalSince(unit.anchorDateTop))
                if delta >= dashedGapThreshold {
                    topConnector = .dashed
                    topColor = HistorySpaceBadge.deletedGray
                    topGrad = false
                } else {
                    topConnector = .solid
                    topColor = above.nodeColor
                    topGrad = above.nodeColor != selfColor
                }
            } else {
                topConnector = .none
                topColor = selfColor
                topGrad = false
            }

            let bottomConnector: HistoryTimelineConnectorStyle
            let bottomColor: RGBAColor
            let bottomGrad: Bool
            if !isLast {
                let below = units[uIdx + 1]
                let delta = abs(unit.anchorDateBottom.timeIntervalSince(below.anchorDateTop))
                if delta >= dashedGapThreshold {
                    bottomConnector = .dashed
                    bottomColor = HistorySpaceBadge.deletedGray
                    bottomGrad = false
                } else {
                    bottomConnector = .solid
                    bottomColor = below.nodeColor
                    bottomGrad = below.nodeColor != selfColor
                }
            } else {
                bottomConnector = .none
                bottomColor = selfColor
                bottomGrad = false
            }

            switch unit {
            case .bundle(let id, let items, let isExpanded):
                let newest = items.first!
                let oldest = items.last!
                let rangeLabel = newest.timeLabel == oldest.timeLabel
                    ? newest.timeLabel
                    : "\(oldest.timeLabel) – \(newest.timeLabel)"
                displayRows.append(.bundle(ActivityTimelineBundleItem(
                    id: id,
                    count: items.count,
                    latestTimeLabel: newest.timeLabel,
                    timeRangeLabel: rangeLabel,
                    localizedLabel: newest.label,
                    category: newest.category,
                    severity: newest.severity,
                    summaryText: newest.summaryText,
                    spaceBadge: newest.spaceBadge,
                    nodeColor: newest.nodeColor,
                    isExpanded: isExpanded,
                    cardPosition: pos,
                    topConnector: topConnector,
                    bottomConnector: bottomConnector,
                    topConnectorColor: topColor,
                    bottomConnectorColor: bottomColor,
                    topConnectorNeedsGradient: topGrad,
                    bottomConnectorNeedsGradient: bottomGrad
                )))

            case .entry(let item, let bundleID):
                displayRows.append(.entry(ActivityTimelineRow(
                    id: "\(item.index)-\(item.event.ts)",
                    event: item.event,
                    date: item.date,
                    hour: item.hour,
                    timeLabel: item.timeLabel,
                    localizedLabel: item.label,
                    category: item.category,
                    severity: item.severity,
                    summaryText: item.summaryText,
                    detailText: item.detailText,
                    spaceBadge: item.spaceBadge,
                    nodeColor: item.nodeColor,
                    bundleID: bundleID,
                    cardPosition: pos,
                    topConnector: topConnector,
                    bottomConnector: bottomConnector,
                    topConnectorColor: topColor,
                    bottomConnectorColor: bottomColor,
                    topConnectorNeedsGradient: topGrad,
                    bottomConnectorNeedsGradient: bottomGrad
                )))
            }
        }

        return ActivityTimelineSnapshot(
            summary: summary,
            hourBuckets: hourBuckets,
            rows: flatRows,
            displayRows: displayRows
        )
    }
}
