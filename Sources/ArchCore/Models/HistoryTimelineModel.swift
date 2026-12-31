import AppKit
import Foundation
import SwiftUI

/// Visual style resolved for a history entry's owning Space (#145).
/// Active / archived Spaces derive a luminous accent from their Space theme; deleted or missing Spaces render in neutral gray.
public struct HistorySpaceBadge: Equatable, Sendable {
    public let spaceID: UUID?
    public let name: String
    public let accentColor: RGBAColor
    public let isDeletedSpace: Bool

    public static let deletedGray = RGBAColor(red: 0.58, green: 0.60, blue: 0.64)
    public static let neutralSlate = RGBAColor(red: 0.62, green: 0.66, blue: 0.74)

    public static func resolve(spaceID: UUID?, spacesByID: [UUID: Space]) -> HistorySpaceBadge {
        guard let spaceID else {
            return HistorySpaceBadge(
                spaceID: nil,
                name: "",
                accentColor: deletedGray,
                isDeletedSpace: true
            )
        }
        guard let space = spacesByID[spaceID] else {
            return HistorySpaceBadge(
                spaceID: spaceID,
                name: "削除済み",
                accentColor: deletedGray,
                isDeletedSpace: true
            )
        }
        return HistorySpaceBadge(
            spaceID: space.id,
            name: space.name,
            accentColor: vividAccent(for: space),
            isDeletedSpace: false
        )
    }

    /// Returns the macOS standard timeline accent color for a Space (#159).
    public static func vividAccent(for space: Space) -> RGBAColor {
        if space.themeColor == .gray {
            return neutralSlate
        }
        return space.themeColor.accentDarkRGBA
    }
}

public enum HistoryTimelineConnectorStyle: Equatable, Sendable {
    case none
    case solid
    case dashed
}

public enum HistoryCardPosition: Equatable, Sendable {
    case single
    case first
    case middle
    case last
}

public struct HistoryDayPillPalette: Equatable, Sendable {
    public let background: RGBAColor
    public let foreground: RGBAColor

    public static let cycle: [HistoryDayPillPalette] = [
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.55, green: 0.90, blue: 0.72),
            foreground: RGBAColor(red: 0.07, green: 0.15, blue: 0.12)
        ),
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.96, green: 0.62, blue: 0.56),
            foreground: RGBAColor(red: 0.17, green: 0.08, blue: 0.07)
        ),
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.56, green: 0.80, blue: 0.98),
            foreground: RGBAColor(red: 0.07, green: 0.13, blue: 0.21)
        ),
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.78, green: 0.68, blue: 0.97),
            foreground: RGBAColor(red: 0.14, green: 0.09, blue: 0.22)
        ),
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.97, green: 0.81, blue: 0.50),
            foreground: RGBAColor(red: 0.20, green: 0.14, blue: 0.05)
        )
    ]

    public static func forDayIndex(_ index: Int) -> HistoryDayPillPalette {
        let count = cycle.count
        let normalized = ((index % count) + count) % count
        return cycle[normalized]
    }
}

public struct HistoryTimelineDayHeader: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let count: Int
    public let pill: HistoryDayPillPalette
    public let passThroughConnector: HistoryTimelineConnectorStyle
    public let passThroughFromColor: RGBAColor?
    public let passThroughToColor: RGBAColor?

    public var passThroughColor: RGBAColor? { passThroughFromColor }
}

/// Google Inbox-style bundle grouping 2+ consecutive history visits to the same domain within `dashedGapThreshold` (10m) (#145).
public struct HistoryTimelineBundleItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let entries: [HistoryEntry]
    public let host: String?
    public let displayDomain: String
    public let leadTitle: String
    public let latestTimeLabel: String
    public let timeRangeLabel: String
    public let spaceBadge: HistorySpaceBadge
    public let isExpanded: Bool
    public let cardPosition: HistoryCardPosition
    public let topConnector: HistoryTimelineConnectorStyle
    public let bottomConnector: HistoryTimelineConnectorStyle
    public let topConnectorColor: RGBAColor
    public let bottomConnectorColor: RGBAColor
    public let topConnectorNeedsGradient: Bool
    public let bottomConnectorNeedsGradient: Bool
}

public struct HistoryTimelineEntryItem: Identifiable, Equatable, Sendable {
    public var id: UUID { entry.id }
    public let entry: HistoryEntry
    public let timeLabel: String
    public let host: String?
    public let displayDomain: String
    public let displayPath: String
    public let displayTitle: String
    public let spaceBadge: HistorySpaceBadge
    public let bundleID: String?
    public let isLastInBundle: Bool
    public let cardPosition: HistoryCardPosition
    public let topConnector: HistoryTimelineConnectorStyle
    public let bottomConnector: HistoryTimelineConnectorStyle
    public let topConnectorColor: RGBAColor
    public let bottomConnectorColor: RGBAColor
    public let topConnectorNeedsGradient: Bool
    public let bottomConnectorNeedsGradient: Bool
}

public extension RGBAColor {
    func blended(with other: RGBAColor, fraction: Double) -> RGBAColor {
        let t = min(1.0, max(0.0, fraction))
        return RGBAColor(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t
        )
    }
}

/// Flattened timeline row fed directly into a single `LazyVStack` so SwiftUI virtualizes
/// individual rows rather than eagerly materializing an entire day or 2,000-entry group (#145).
public enum HistoryTimelineRow: Identifiable, Equatable, Sendable {
    case dayHeader(HistoryTimelineDayHeader)
    case bundle(HistoryTimelineBundleItem)
    case entry(HistoryTimelineEntryItem)

    public var id: String {
        switch self {
        case .dayHeader(let header):
            return "day:\(header.id)"
        case .bundle(let bundle):
            return bundle.id
        case .entry(let item):
            return "entry:\(item.entry.id.uuidString)"
        }
    }
}

public enum HistorySpaceFilter: Equatable, Hashable, Sendable {
    case all
    case space(UUID)
    case deletedSpaces
}

/// Precomputed timeline builder for the Cmd+Y History & Archive drawer (#145).
public enum HistoryTimelineBuilder {
    /// Time gap threshold (10 minutes = 600s) above which the timeline axis switches to a dashed line.
    public static let dashedGapThreshold: TimeInterval = 600

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d EEEE"
        return f
    }()

    public static func buildRows(
        entries: [HistoryEntry],
        spaces: [Space],
        query: String = "",
        spaceFilter: HistorySpaceFilter = .all,
        bundleConsecutiveDomains: Bool = true,
        expandedBundleIDs: Set<String> = [],
        calendar: Calendar = .current
    ) -> [HistoryTimelineRow] {
        let index = prepare(entries: entries, spaces: spaces, calendar: calendar)
        return index.result(query: query, filter: spaceFilter, bundle: bundleConsecutiveDomains,
                            expanded: expandedBundleIDs).rows
    }

    struct PreparedEntry {
        let entry: HistoryEntry
        let dayKey: String
        let dayTitle: String
        let timeLabel: String
        let host: String?
        let displayDomain: String
        let lowercasedDomain: String
        let displayPath: String
        let displayTitle: String
        let searchTitle: String
        let searchURL: String
        let searchSpace: String
        let badge: HistorySpaceBadge
    }

    struct Index {
        let items: [PreparedEntry]
        let knownIDs: Set<UUID>
        let hasDeleted: Bool

        func normalized(_ filter: HistorySpaceFilter) -> HistorySpaceFilter {
            switch filter {
            case .space(let id) where !knownIDs.contains(id): return .all
            case .deletedSpaces where !hasDeleted: return .all
            default: return filter
            }
        }

        /// 新規履歴 1 件を全件再パースなしで先頭へ O(1) 差し込みする差分更新ヘルパー (#157)。
        func prepending(
            entry: HistoryEntry,
            spaces: [Space],
            maxActiveCount: Int = 2000,
            calendar: Calendar = .current
        ) -> Index {
            let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
            let newItem = HistoryTimelineBuilder.prepareSingle(
                entry: entry,
                spacesByID: spacesByID,
                calendar: calendar
            )
            var nextItems: [PreparedEntry] = []
            nextItems.reserveCapacity(min(items.count + 1, maxActiveCount + 64))
            nextItems.append(newItem)
            var activeCount = entry.isArchived ? 0 : 1
            for existing in items {
                if !existing.entry.isArchived {
                    activeCount += 1
                    if activeCount > maxActiveCount { continue }
                }
                nextItems.append(existing)
            }
            return Index(
                items: nextItems,
                knownIDs: knownIDs,
                hasDeleted: hasDeleted || newItem.badge.isDeletedSpace
            )
        }

        func result(query: String, filter: HistorySpaceFilter, bundle: Bool, expanded: Set<String>) -> Result {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var counts: [HistorySpaceFilter: Int] = [:]
            var matches: [PreparedEntry] = []
            matches.reserveCapacity(items.count)
            for item in items {
                guard term.isEmpty || item.searchTitle.contains(term) || item.searchURL.contains(term)
                        || item.searchSpace.contains(term) else { continue }
                let key: HistorySpaceFilter = item.badge.isDeletedSpace
                    ? .deletedSpaces : item.badge.spaceID.map(HistorySpaceFilter.space) ?? .deletedSpaces
                counts[.all, default: 0] += 1
                counts[key, default: 0] += 1
                if filter == .all || filter == key { matches.append(item) }
            }
            return Result(rows: layout(matches, bundleConsecutiveDomains: bundle, expandedBundleIDs: expanded),
                          counts: counts)
        }
    }

    struct Result {
        var rows: [HistoryTimelineRow] = []
        var counts: [HistorySpaceFilter: Int] = [:]

        func visibleSelection(_ ids: Set<UUID>) -> Set<UUID> {
            guard !ids.isEmpty else { return [] }
            return Set(rows.compactMap { row in
                if case .entry(let item) = row, ids.contains(item.id) { return item.id }
                return nil
            })
        }
    }

    static func prepareSingle(
        entry: HistoryEntry,
        spacesByID: [UUID: Space],
        calendar: Calendar = .current
    ) -> PreparedEntry {
        let activeDayHeaderFormatter: DateFormatter
        if calendar.timeZone == TimeZone.current && calendar.identifier == Calendar.current.identifier {
            activeDayHeaderFormatter = dayHeaderFormatter
        } else {
            let headerF = DateFormatter()
            headerF.locale = Locale(identifier: "ja_JP")
            headerF.calendar = calendar
            headerF.timeZone = calendar.timeZone
            headerF.dateFormat = "M/d EEEE"
            activeDayHeaderFormatter = headerF
        }
        let badge = HistorySpaceBadge.resolve(spaceID: entry.spaceID, spacesByID: spacesByID)
        let parsedURL = URL(string: entry.urlString)
        let host = URLResolver.host(for: parsedURL)
        let domain = host ?? strippedScheme(entry.urlString)
        let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? domain : trimmedTitle

        let pathSuffix: String
        if let path = parsedURL?.path, !path.isEmpty, path != "/" {
            if let queryPart = parsedURL?.query, !queryPart.isEmpty {
                pathSuffix = "\(domain)\(path)?\(queryPart)"
            } else {
                pathSuffix = "\(domain)\(path)"
            }
        } else {
            pathSuffix = domain
        }

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: entry.visitedAt)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0

        let dayKey = "\(year)-\(month < 10 ? "0" : "")\(month)-\(day < 10 ? "0" : "")\(day)"
        let timeLabel = "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
        let dayTitle = activeDayHeaderFormatter.string(from: entry.visitedAt)

        return PreparedEntry(
            entry: entry,
            dayKey: dayKey,
            dayTitle: dayTitle,
            timeLabel: timeLabel,
            host: host,
            displayDomain: domain,
            lowercasedDomain: domain.lowercased(),
            displayPath: pathSuffix,
            displayTitle: displayTitle,
            searchTitle: displayTitle.lowercased(),
            searchURL: entry.urlString.lowercased(),
            searchSpace: badge.name.lowercased(),
            badge: badge
        )
    }

    static func prepare(entries: [HistoryEntry], spaces: [Space], calendar: Calendar = .current) -> Index {
        let activeDayHeaderFormatter: DateFormatter
        if calendar.timeZone == TimeZone.current && calendar.identifier == Calendar.current.identifier {
            activeDayHeaderFormatter = dayHeaderFormatter
        } else {
            let headerF = DateFormatter()
            headerF.locale = Locale(identifier: "ja_JP")
            headerF.calendar = calendar
            headerF.timeZone = calendar.timeZone
            headerF.dateFormat = "M/d EEEE"
            activeDayHeaderFormatter = headerF
        }

        let badges = Dictionary(uniqueKeysWithValues: spaces.map { space in
            (space.id, HistorySpaceBadge.resolve(spaceID: space.id, spacesByID: [space.id: space]))
        })
        var hasDeleted = false
        var prepared: [PreparedEntry] = []
        prepared.reserveCapacity(entries.count)
        // 日付ごとのヘッダー文字列 (`M/d EEEE`) をキャッシュし、2,000 件でも ICU DateFormatter 呼び出しを日数分のみに抑える (#157)
        var dayTitleCache: [String: String] = [:]
        dayTitleCache.reserveCapacity(32)

        for entry in entries {
            let badge = entry.spaceID.flatMap { badges[$0] }
                ?? HistorySpaceBadge.resolve(spaceID: entry.spaceID, spacesByID: [:])
            if badge.isDeletedSpace { hasDeleted = true }
            let parsedURL = URL(string: entry.urlString)
            let host = URLResolver.host(for: parsedURL)
            let domain = host ?? strippedScheme(entry.urlString)
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = trimmedTitle.isEmpty ? domain : trimmedTitle

            let pathSuffix: String
            if let path = parsedURL?.path, !path.isEmpty, path != "/" {
                if let queryPart = parsedURL?.query, !queryPart.isEmpty {
                    pathSuffix = "\(domain)\(path)?\(queryPart)"
                } else {
                    pathSuffix = "\(domain)\(path)"
                }
            } else {
                pathSuffix = domain
            }

            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: entry.visitedAt)
            let year = comps.year ?? 1970
            let month = comps.month ?? 1
            let day = comps.day ?? 1
            let hour = comps.hour ?? 0
            let minute = comps.minute ?? 0

            let dayKey = "\(year)-\(month < 10 ? "0" : "")\(month)-\(day < 10 ? "0" : "")\(day)"
            let timeLabel = "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
            let dayTitle: String
            if let cached = dayTitleCache[dayKey] {
                dayTitle = cached
            } else {
                let formatted = activeDayHeaderFormatter.string(from: entry.visitedAt)
                dayTitleCache[dayKey] = formatted
                dayTitle = formatted
            }

            prepared.append(PreparedEntry(
                entry: entry,
                dayKey: dayKey,
                dayTitle: dayTitle,
                timeLabel: timeLabel,
                host: host,
                displayDomain: domain,
                lowercasedDomain: domain.lowercased(),
                displayPath: pathSuffix,
                displayTitle: displayTitle,
                searchTitle: displayTitle.lowercased(),
                searchURL: entry.urlString.lowercased(),
                searchSpace: badge.name.lowercased(),
                badge: badge
            ))
        }

        return Index(items: prepared, knownIDs: Set(badges.keys), hasDeleted: hasDeleted)
    }

    private static func layout(
        _ prepared: [PreparedEntry], bundleConsecutiveDomains: Bool, expandedBundleIDs: Set<String>
    ) -> [HistoryTimelineRow] {
        guard !prepared.isEmpty else { return [] }

        // Group consecutive entries by calendar day
        struct DayBucket {
            let dayKey: String
            let dayTitle: String
            var items: [PreparedEntry]
        }

        var buckets: [DayBucket] = []
        for item in prepared {
            if let lastIdx = buckets.indices.last, buckets[lastIdx].dayKey == item.dayKey {
                buckets[lastIdx].items.append(item)
            } else {
                buckets.append(DayBucket(dayKey: item.dayKey, dayTitle: item.dayTitle, items: [item]))
            }
        }

        // Convert each day bucket into display units (bundles + expanded children or single entries)
        enum DisplayUnit {
            case bundle(id: String, items: [PreparedEntry], isExpanded: Bool)
            case entry(item: PreparedEntry, bundleID: String?, isLastInBundle: Bool)

            var anchorDateTop: Date {
                switch self {
                case .bundle(_, let items, _): return items.first!.entry.visitedAt
                case .entry(let item, _, _): return item.entry.visitedAt
                }
            }

            var anchorDateBottom: Date {
                switch self {
                case .bundle(_, let items, let isExpanded):
                    return isExpanded ? items.first!.entry.visitedAt : items.last!.entry.visitedAt
                case .entry(let item, _, _):
                    return item.entry.visitedAt
                }
            }

            var accentColor: RGBAColor {
                switch self {
                case .bundle(_, let items, _): return items.first!.badge.accentColor
                case .entry(let item, _, _): return item.badge.accentColor
                }
            }
        }

        struct DayDisplayBucket {
            let dayKey: String
            let dayTitle: String
            let rawItemCount: Int
            let units: [DisplayUnit]
        }

        var displayBuckets: [DayDisplayBucket] = []
        displayBuckets.reserveCapacity(buckets.count)

        for bucket in buckets {
            var units: [DisplayUnit] = []
            if !bundleConsecutiveDomains {
                units = bucket.items.map { .entry(item: $0, bundleID: nil, isLastInBundle: false) }
            } else {
                var idx = 0
                while idx < bucket.items.count {
                    let start = bucket.items[idx]
                    var end = idx + 1
                    while end < bucket.items.count {
                        let prev = bucket.items[end - 1]
                        let candidate = bucket.items[end]
                        let sameDomain = candidate.lowercasedDomain == start.lowercasedDomain
                        let sameSpace = candidate.badge.spaceID == start.badge.spaceID
                            && candidate.badge.isDeletedSpace == start.badge.isDeletedSpace
                        let withinGapThreshold = abs(prev.entry.visitedAt.timeIntervalSince(candidate.entry.visitedAt)) < dashedGapThreshold
                        if sameDomain && sameSpace && withinGapThreshold {
                            end += 1
                        } else {
                            break
                        }
                    }

                    if end - idx >= 2 {
                        let run = Array(bucket.items[idx..<end])
                        let bundleID = "bundle:\(run[0].entry.id.uuidString)"
                        let isExpanded = expandedBundleIDs.contains(bundleID)
                        units.append(.bundle(id: bundleID, items: run, isExpanded: isExpanded))
                        if isExpanded {
                            for (childIdx, child) in run.enumerated() {
                                units.append(.entry(
                                    item: child,
                                    bundleID: bundleID,
                                    isLastInBundle: childIdx == run.count - 1
                                ))
                            }
                        }
                    } else {
                        units.append(.entry(item: start, bundleID: nil, isLastInBundle: false))
                    }
                    idx = end
                }
            }

            displayBuckets.append(DayDisplayBucket(
                dayKey: bucket.dayKey,
                dayTitle: bucket.dayTitle,
                rawItemCount: bucket.items.count,
                units: units
            ))
        }

        // Flatten into HistoryTimelineRow with exact 10m dashed thresholds and sharp-edge gradients
        var rows: [HistoryTimelineRow] = []
        rows.reserveCapacity(prepared.count + displayBuckets.count)

        for (dayIndex, dayBucket) in displayBuckets.enumerated() {
            let prevDayLastUnit = dayIndex > 0 ? displayBuckets[dayIndex - 1].units.last : nil
            let firstUnit = dayBucket.units[0]

            let headerPassThrough: HistoryTimelineConnectorStyle
            let headerFrom: RGBAColor?
            let headerTo: RGBAColor?
            if let prev = prevDayLastUnit {
                let delta = abs(prev.anchorDateBottom.timeIntervalSince(firstUnit.anchorDateTop))
                if delta >= dashedGapThreshold {
                    headerPassThrough = .dashed
                    headerFrom = HistorySpaceBadge.deletedGray
                    headerTo = HistorySpaceBadge.deletedGray
                } else {
                    headerPassThrough = .solid
                    headerFrom = prev.accentColor
                    headerTo = firstUnit.accentColor
                }
            } else {
                headerPassThrough = .none
                headerFrom = nil
                headerTo = nil
            }

            rows.append(.dayHeader(HistoryTimelineDayHeader(
                id: dayBucket.dayKey,
                title: dayBucket.dayTitle,
                count: dayBucket.rawItemCount,
                pill: HistoryDayPillPalette.forDayIndex(dayIndex),
                passThroughConnector: headerPassThrough,
                passThroughFromColor: headerFrom,
                passThroughToColor: headerTo
            )))

            let unitCount = dayBucket.units.count
            for (uIdx, unit) in dayBucket.units.enumerated() {
                let isFirst = uIdx == 0
                let isLast = uIdx == unitCount - 1
                let cardPos: HistoryCardPosition = unitCount == 1 ? .single : (isFirst ? .first : (isLast ? .last : .middle))
                let selfColor = unit.accentColor

                let topConnector: HistoryTimelineConnectorStyle
                let topColor: RGBAColor
                let topGrad: Bool
                if !isFirst {
                    let above = dayBucket.units[uIdx - 1]
                    let delta = abs(above.anchorDateBottom.timeIntervalSince(unit.anchorDateTop))
                    if delta >= dashedGapThreshold {
                        topConnector = .dashed
                        topColor = HistorySpaceBadge.deletedGray
                        topGrad = false
                    } else {
                        topConnector = .solid
                        topColor = above.accentColor
                        topGrad = above.accentColor != selfColor
                    }
                } else if let prev = prevDayLastUnit {
                    let delta = abs(prev.anchorDateBottom.timeIntervalSince(unit.anchorDateTop))
                    if delta >= dashedGapThreshold {
                        topConnector = .dashed
                        topColor = HistorySpaceBadge.deletedGray
                        topGrad = false
                    } else {
                        topConnector = .solid
                        topColor = selfColor
                        topGrad = false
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
                    let below = dayBucket.units[uIdx + 1]
                    let delta = abs(unit.anchorDateBottom.timeIntervalSince(below.anchorDateTop))
                    if delta >= dashedGapThreshold {
                        bottomConnector = .dashed
                        bottomColor = HistorySpaceBadge.deletedGray
                        bottomGrad = false
                    } else {
                        bottomConnector = .solid
                        bottomColor = below.accentColor
                        bottomGrad = below.accentColor != selfColor
                    }
                } else if dayIndex < displayBuckets.count - 1, let nextFirst = displayBuckets[dayIndex + 1].units.first {
                    let delta = abs(unit.anchorDateBottom.timeIntervalSince(nextFirst.anchorDateTop))
                    if delta >= dashedGapThreshold {
                        bottomConnector = .dashed
                        bottomColor = HistorySpaceBadge.deletedGray
                        bottomGrad = false
                    } else {
                        bottomConnector = .solid
                        bottomColor = selfColor
                        bottomGrad = false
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
                    rows.append(.bundle(HistoryTimelineBundleItem(
                        id: id,
                        entries: items.map(\.entry),
                        host: newest.host,
                        displayDomain: newest.displayDomain,
                        leadTitle: newest.displayTitle,
                        latestTimeLabel: newest.timeLabel,
                        timeRangeLabel: rangeLabel,
                        spaceBadge: newest.badge,
                        isExpanded: isExpanded,
                        cardPosition: cardPos,
                        topConnector: topConnector,
                        bottomConnector: bottomConnector,
                        topConnectorColor: topColor,
                        bottomConnectorColor: bottomColor,
                        topConnectorNeedsGradient: topGrad,
                        bottomConnectorNeedsGradient: bottomGrad
                    )))

                case .entry(let item, let bundleID, let isLastInBundle):
                    rows.append(.entry(HistoryTimelineEntryItem(
                        entry: item.entry,
                        timeLabel: item.timeLabel,
                        host: item.host,
                        displayDomain: item.displayDomain,
                        displayPath: item.displayPath,
                        displayTitle: item.displayTitle,
                        spaceBadge: item.badge,
                        bundleID: bundleID,
                        isLastInBundle: isLastInBundle,
                        cardPosition: cardPos,
                        topConnector: topConnector,
                        bottomConnector: bottomConnector,
                        topConnectorColor: topColor,
                        bottomConnectorColor: bottomColor,
                        topConnectorNeedsGradient: topGrad,
                        bottomConnectorNeedsGradient: bottomGrad
                    )))
                }
            }
        }

        return rows
    }

    private static func strippedScheme(_ urlString: String) -> String {
        if urlString.hasPrefix("https://") {
            return String(urlString.dropFirst("https://".count))
        }
        if urlString.hasPrefix("http://") {
            return String(urlString.dropFirst("http://".count))
        }
        return urlString
    }
}
