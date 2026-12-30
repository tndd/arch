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

    /// Derives a crisp, high-contrast timeline accent color from a Space's theme gradient so dark
    /// spaces like Midnight Indigo or Forest Pine remain vivid and easily distinguishable.
    public static func vividAccent(for space: Space) -> RGBAColor {
        // Pick whichever endpoint has stronger chroma so the accent reflects the space's true hue.
        let source = space.secondaryColor.chroma > space.primaryColor.chroma
            ? space.secondaryColor
            : space.primaryColor

        if source.chroma <= 0.06 {
            // Achromatic neutral spaces (e.g. Arc Graphite) use a clean luminous slate.
            return neutralSlate
        }

        let ns = NSColor(srgbRed: source.red, green: source.green, blue: source.blue, alpha: 1.0)
        var hue: CGFloat = 0
        var sat: CGFloat = 0
        var bri: CGFloat = 0
        var alpha: CGFloat = 0
        ns.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)

        let liftedSat = min(0.82, max(0.56, sat * 1.18))
        let liftedBri = min(0.96, max(0.84, bri * 1.45))
        let lifted = NSColor(hue: hue, saturation: liftedSat, brightness: liftedBri, alpha: 1.0)
            .usingColorSpace(.sRGB) ?? ns

        return RGBAColor(
            red: Double(lifted.redComponent),
            green: Double(lifted.greenComponent),
            blue: Double(lifted.blueComponent),
            alpha: 1.0
        )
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
        // Mint (reference 12/29)
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.55, green: 0.90, blue: 0.72),
            foreground: RGBAColor(red: 0.07, green: 0.15, blue: 0.12)
        ),
        // Coral (reference 12/28)
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.96, green: 0.62, blue: 0.56),
            foreground: RGBAColor(red: 0.17, green: 0.08, blue: 0.07)
        ),
        // Sky
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.56, green: 0.80, blue: 0.98),
            foreground: RGBAColor(red: 0.07, green: 0.13, blue: 0.21)
        ),
        // Lavender
        HistoryDayPillPalette(
            background: RGBAColor(red: 0.78, green: 0.68, blue: 0.97),
            foreground: RGBAColor(red: 0.14, green: 0.09, blue: 0.22)
        ),
        // Amber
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

    /// Backwards-compatible convenience for single-color checks.
    public var passThroughColor: RGBAColor? { passThroughFromColor }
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
    public let cardPosition: HistoryCardPosition
    public let topConnector: HistoryTimelineConnectorStyle
    public let bottomConnector: HistoryTimelineConnectorStyle
    public let topConnectorColor: RGBAColor
    public let bottomConnectorColor: RGBAColor
    /// Whether the top/bottom connector directly touches an adjacent row of a different color
    /// (true when no day header separates them and the neighbor has a distinct color).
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
    case entry(HistoryTimelineEntryItem)

    public var id: String {
        switch self {
        case .dayHeader(let header):
            return "day:\(header.id)"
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
    /// Time gap threshold (1 hour = 3,600s) above which the timeline axis switches to a dashed line.
    public static let dashedGapThreshold: TimeInterval = 3_600

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d EEEE"
        return f
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    public static func buildRows(
        entries: [HistoryEntry],
        spaces: [Space],
        query: String = "",
        spaceFilter: HistorySpaceFilter = .all,
        calendar: Calendar = .current
    ) -> [HistoryTimelineRow] {
        let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Filter and pre-extract metadata once per matching entry.
        struct PreparedEntry {
            let entry: HistoryEntry
            let dayKey: String
            let dayTitle: String
            let timeLabel: String
            let host: String?
            let displayDomain: String
            let displayPath: String
            let displayTitle: String
            let badge: HistorySpaceBadge
        }

        var prepared: [PreparedEntry] = []
        prepared.reserveCapacity(entries.count)

        for entry in entries {
            let badge = HistorySpaceBadge.resolve(spaceID: entry.spaceID, spacesByID: spacesByID)

            switch spaceFilter {
            case .all:
                break
            case .space(let targetID):
                guard entry.spaceID == targetID else { continue }
            case .deletedSpaces:
                guard badge.isDeletedSpace else { continue }
            }

            let parsedURL = URL(string: entry.urlString)
            let host = URLResolver.host(for: parsedURL)
            let domain = host ?? strippedScheme(entry.urlString)
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = trimmedTitle.isEmpty ? domain : trimmedTitle

            if !trimmedQuery.isEmpty {
                let matchesTitle = displayTitle.lowercased().contains(trimmedQuery)
                let matchesURL = entry.urlString.lowercased().contains(trimmedQuery)
                let matchesSpace = !badge.name.isEmpty && badge.name.lowercased().contains(trimmedQuery)
                if !matchesTitle && !matchesURL && !matchesSpace {
                    continue
                }
            }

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

            let dayKey = dayKeyFormatter.string(from: entry.visitedAt)
            let dayTitle = dayHeaderFormatter.string(from: entry.visitedAt)
            let timeLabel = timeFormatter.string(from: entry.visitedAt)

            prepared.append(PreparedEntry(
                entry: entry,
                dayKey: dayKey,
                dayTitle: dayTitle,
                timeLabel: timeLabel,
                host: host,
                displayDomain: domain,
                displayPath: pathSuffix,
                displayTitle: displayTitle,
                badge: badge
            ))
        }

        guard !prepared.isEmpty else { return [] }

        // 2. Group consecutive entries by calendar day (history is already newest-first).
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

        // 3. Flatten into day headers + card rows with cross-day 1h connector continuity.
        var rows: [HistoryTimelineRow] = []
        rows.reserveCapacity(prepared.count + buckets.count)

        for (dayIndex, bucket) in buckets.enumerated() {
            let prevBucketLast = dayIndex > 0 ? buckets[dayIndex - 1].items.last : nil
            let firstItem = bucket.items[0]

            let headerPassThrough: HistoryTimelineConnectorStyle
            let headerPassThroughFromColor: RGBAColor?
            let headerPassThroughToColor: RGBAColor?
            if let prev = prevBucketLast {
                let delta = abs(prev.entry.visitedAt.timeIntervalSince(firstItem.entry.visitedAt))
                headerPassThrough = delta >= dashedGapThreshold ? .dashed : .solid
                if delta >= dashedGapThreshold {
                    headerPassThroughFromColor = HistorySpaceBadge.deletedGray
                    headerPassThroughToColor = HistorySpaceBadge.deletedGray
                } else {
                    headerPassThroughFromColor = prev.badge.accentColor
                    headerPassThroughToColor = firstItem.badge.accentColor
                }
            } else {
                headerPassThrough = .none
                headerPassThroughFromColor = nil
                headerPassThroughToColor = nil
            }

            rows.append(.dayHeader(HistoryTimelineDayHeader(
                id: bucket.dayKey,
                title: bucket.dayTitle,
                count: bucket.items.count,
                pill: HistoryDayPillPalette.forDayIndex(dayIndex),
                passThroughConnector: headerPassThrough,
                passThroughFromColor: headerPassThroughFromColor,
                passThroughToColor: headerPassThroughToColor
            )))

            let itemCount = bucket.items.count
            for (idx, item) in bucket.items.enumerated() {
                let isFirst = idx == 0
                let isLast = idx == itemCount - 1
                let cardPos: HistoryCardPosition
                if itemCount == 1 {
                    cardPos = .single
                } else if isFirst {
                    cardPos = .first
                } else if isLast {
                    cardPos = .last
                } else {
                    cardPos = .middle
                }

                let selfColor = item.badge.accentColor

                // Top connector (to chronologically newer item above)
                let topConnector: HistoryTimelineConnectorStyle
                let topColor: RGBAColor
                let topNeedsGradient: Bool
                if !isFirst {
                    let above = bucket.items[idx - 1]
                    let delta = abs(above.entry.visitedAt.timeIntervalSince(item.entry.visitedAt))
                    if delta >= dashedGapThreshold {
                        topConnector = .dashed
                        topColor = HistorySpaceBadge.deletedGray
                        topNeedsGradient = false
                    } else {
                        topConnector = .solid
                        topColor = above.badge.accentColor
                        topNeedsGradient = above.badge.accentColor != selfColor
                    }
                } else if let prev = prevBucketLast {
                    let delta = abs(prev.entry.visitedAt.timeIntervalSince(item.entry.visitedAt))
                    if delta >= dashedGapThreshold {
                        topConnector = .dashed
                        topColor = HistorySpaceBadge.deletedGray
                        topNeedsGradient = false
                    } else {
                        // Day header already transitions from prev's color to selfColor.
                        topConnector = .solid
                        topColor = selfColor
                        topNeedsGradient = false
                    }
                } else {
                    topConnector = .none
                    topColor = selfColor
                    topNeedsGradient = false
                }

                // Bottom connector (to chronologically older item below)
                let bottomConnector: HistoryTimelineConnectorStyle
                let bottomColor: RGBAColor
                let bottomNeedsGradient: Bool
                if !isLast {
                    let below = bucket.items[idx + 1]
                    let delta = abs(item.entry.visitedAt.timeIntervalSince(below.entry.visitedAt))
                    if delta >= dashedGapThreshold {
                        bottomConnector = .dashed
                        bottomColor = HistorySpaceBadge.deletedGray
                        bottomNeedsGradient = false
                    } else {
                        bottomConnector = .solid
                        bottomColor = below.badge.accentColor
                        bottomNeedsGradient = below.badge.accentColor != selfColor
                    }
                } else if dayIndex < buckets.count - 1, let nextFirst = buckets[dayIndex + 1].items.first {
                    let delta = abs(item.entry.visitedAt.timeIntervalSince(nextFirst.entry.visitedAt))
                    if delta >= dashedGapThreshold {
                        bottomConnector = .dashed
                        bottomColor = HistorySpaceBadge.deletedGray
                        bottomNeedsGradient = false
                    } else {
                        // Day header handles the transition to nextFirst's color.
                        bottomConnector = .solid
                        bottomColor = selfColor
                        bottomNeedsGradient = false
                    }
                } else {
                    bottomConnector = .none
                    bottomColor = selfColor
                    bottomNeedsGradient = false
                }

                rows.append(.entry(HistoryTimelineEntryItem(
                    entry: item.entry,
                    timeLabel: item.timeLabel,
                    host: item.host,
                    displayDomain: item.displayDomain,
                    displayPath: item.displayPath,
                    displayTitle: item.displayTitle,
                    spaceBadge: item.badge,
                    cardPosition: cardPos,
                    topConnector: topConnector,
                    bottomConnector: bottomConnector,
                    topConnectorColor: topColor,
                    bottomConnectorColor: bottomColor,
                    topConnectorNeedsGradient: topNeedsGradient,
                    bottomConnectorNeedsGradient: bottomNeedsGradient
                )))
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
