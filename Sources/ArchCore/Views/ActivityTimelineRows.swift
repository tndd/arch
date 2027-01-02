import AppKit
import SwiftUI

/// Fixed column widths shared across single rows and bundled rows so the URL / summary column
/// aligns vertically to the exact pixel (#145).
internal enum ActivityColumnMetrics {
    static let axisWidth: CGFloat = 24
    static let timeWidth: CGFloat = 58
    static let labelColumnWidth: CGFloat = 108
    /// Fixed trailing Space slot width so right-aligned stack pills line up vertically across rows.
    static let spaceBadgeSlotWidth: CGFloat = 80
}

internal struct ActivityTimelineBundleRowView: View {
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
        TimelineAxisColumnView(
            width: ActivityColumnMetrics.axisWidth,
            nodeKind: .bundle,
            nodeRGBA: bundle.nodeColor,
            topConnector: bundle.topConnector,
            bottomConnector: bundle.bottomConnector,
            topConnectorColor: bundle.topConnectorColor,
            bottomConnectorColor: bundle.bottomConnectorColor,
            topConnectorNeedsGradient: bundle.topConnectorNeedsGradient,
            bottomConnectorNeedsGradient: bundle.bottomConnectorNeedsGradient
        )
    }

    private var bundleCardColumn: some View {
        let badgeColor = bundle.nodeColor.color

        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(bundle.latestTimeLabel)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.drawerInk.opacity(0.50))
                    .frame(width: ActivityColumnMetrics.timeWidth, alignment: .leading)

                // Strictly fixed-width label column so URL/summary column aligns identically with single rows
                HStack(spacing: 0) {
                    Text(bundle.localizedLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.drawerAccent(bundle.nodeColor))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Spacer(minLength: 0)
                }
                .frame(width: ActivityColumnMetrics.labelColumnWidth, alignment: .leading)

                Text(bundle.summaryText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.drawerInk.opacity(0.94))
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
                    .foregroundStyle(bundle.isExpanded ? Color.drawerInk : Color.drawerAccent(bundle.nodeColor))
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
                    .fill(Color.drawerInk.opacity(0.055))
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
        .help(L10n.tr("\(bundle.localizedLabel) ×\(bundle.count)（\(bundle.timeRangeLabel)）— クリックで展開"))
    }
}

// MARK: - Timeline Log Row (Fixed Column Alignment + Sharp-Gradient Axis + Compact Details)

internal struct ActivityTimelineRowView: View {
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
        return isBundledChild ? Color.drawerWell.opacity(0.16) : surface.cardFill
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            rowCardColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        TimelineAxisColumnView(
            width: ActivityColumnMetrics.axisWidth,
            nodeKind: isBundledChild ? .bundledChild : .single,
            nodeRGBA: row.nodeColor,
            topConnector: row.topConnector,
            bottomConnector: row.bottomConnector,
            topConnectorColor: row.topConnectorColor,
            bottomConnectorColor: row.bottomConnectorColor,
            topConnectorNeedsGradient: row.topConnectorNeedsGradient,
            bottomConnectorNeedsGradient: row.bottomConnectorNeedsGradient,
            nodeCenterY: isExpanded ? 18 : nil
        )
    }

    private var rowCardColumn: some View {
        let badgeColor = row.nodeColor.color

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Text(row.timeLabel)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Color.drawerInk.opacity(0.48))
                    .frame(width: ActivityColumnMetrics.timeWidth, alignment: .leading)

                // Fixed-width label column so URL/summary always starts at the exact same X offset
                HStack(spacing: 0) {
                    Text(row.localizedLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.drawerAccent(row.nodeColor).opacity(isBundledChild ? 0.85 : 1.0))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Spacer(minLength: 0)
                }
                .frame(width: ActivityColumnMetrics.labelColumnWidth, alignment: .leading)

                Text(row.summaryText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.drawerInk.opacity(0.90))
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
                            .foregroundStyle(Color.drawerInk.opacity(0.56))

                        if let url = row.event.url, !url.isEmpty {
                            Text(url)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(surface.accentColor.opacity(0.90))
                                .textSelection(.enabled)
                        }

                        if let detail = row.detailText, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Color.drawerInk.opacity(0.72))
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
                            .foregroundStyle(Color.drawerInk.opacity(0.70))
                            .frame(width: 24, height: 24)
                            .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("このログ行をコピー"))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.drawerWell.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                    .fill(Color.drawerInk.opacity(0.05))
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

internal struct ActivitySpacePillView: View {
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
                    ? Color.drawerInk.opacity(0.52)
                    : Color.drawerAccent(spaceBadge.accentColor).opacity(0.94)
            )
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(spaceBadge.accentColor.color.opacity(0.14), in: Capsule())
    }
}
