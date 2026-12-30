import AppKit
import SwiftUI

// MARK: - Day Header Row

struct HistoryDayHeaderRowView: View {
    let header: HistoryTimelineDayHeader
    private let axisWidth: CGFloat = 26

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if header.passThroughConnector != .none,
                   let fromColor = header.passThroughFromColor,
                   let toColor = header.passThroughToColor {
                    HistoryTimelineSegmentLine(
                        style: header.passThroughConnector,
                        topRGBA: fromColor,
                        bottomRGBA: toColor,
                        transitionShape: fromColor == toColor ? .uniform : .sharpCenter
                    )
                    .frame(width: 2)
                }
            }
            .frame(width: axisWidth)
            .frame(maxHeight: .infinity)

            HStack(spacing: 10) {
                Text(header.title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(header.pill.foreground.color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 3.5)
                    .background(header.pill.background.color, in: Capsule())

                Rectangle()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 1)

                Text("\(header.count)件")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.50))
            }
            .padding(.top, header.passThroughConnector == .none ? 4 : 13)
            .padding(.bottom, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Google Inbox-Style Consecutive Domain Bundle Row

struct HistoryTimelineBundleRowView: View {
    let bundle: HistoryTimelineBundleItem
    let isKeyboardHighlighted: Bool
    let surface: LibraryDrawerSurfacePalette
    let onToggleExpand: () -> Void
    let onArchiveAll: () -> Void

    @State private var isHovered: Bool = false

    private let axisWidth: CGFloat = 26
    private let cardCornerRadius: CGFloat = 14

    private var hasArchivedEntries: Bool {
        bundle.entries.contains(where: \.isArchived)
    }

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

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            bundleCardColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = bundle.spaceBadge.accentColor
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
                    .frame(width: 2, height: geo.size.height - midY)
                    .position(x: midX, y: midY + (geo.size.height - midY) * 0.5)
                }

                Circle()
                    .fill(surface.backgroundBottom)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .strokeBorder(dotColor.opacity(bundle.isExpanded ? 0.95 : 0.78), lineWidth: 1.6)
                    )
                    .position(x: midX, y: midY)

                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: dotColor.opacity(0.45), radius: 3)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: axisWidth)
    }

    private var bundleCardColumn: some View {
        let badge = bundle.spaceBadge
        let accent = badge.accentColor.color

        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(bundle.latestTimeLabel)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.54))
                    .frame(width: 38, alignment: .leading)

                // Stacked double-plate favicon icon (Google Inbox bundle feel)
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 26, height: 26)
                        .offset(x: 2.5, y: 2.5)

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: 27, height: 27)
                        .shadow(color: .black.opacity(0.24), radius: 2, y: 1)

                    FaviconView(
                        host: bundle.host,
                        fallbackText: bundle.displayDomain,
                        size: 16,
                        isDarkBackground: false
                    )
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(bundle.leadTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("\(bundle.displayDomain) ・ ほか\(bundle.entries.count - 1)ページ（\(bundle.timeRangeLabel)）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.54))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right-aligned stack pill + fixed-width Space slot so stack badges align vertically across rows
                HStack(spacing: 6) {
                    if hasArchivedEntries && !isHovered {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                    }

                    HStack(spacing: 3) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 9))
                        Text("\(bundle.entries.count)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        Image(systemName: bundle.isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(bundle.isExpanded ? .white : accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        (bundle.isExpanded ? accent.opacity(0.45) : accent.opacity(0.18)),
                        in: Capsule()
                    )
                    .fixedSize(horizontal: true, vertical: false)

                    if isHovered {
                        Button {
                            onArchiveAll()
                        } label: {
                            Image(systemName: "archivebox")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                                .frame(width: 26, height: 26)
                                .background(
                                    HistoryTimelineStyle.archiveOrange.opacity(0.18),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("まとめてアーカイブ")
                        .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    } else {
                        HistoryTrailingSpaceBadgeView(badge: badge)
                            .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, bundle.isExpanded ? 9 : 7)

            if !bundle.isExpanded {
                HStack(spacing: 0) {
                    Spacer(minLength: 16)
                    Capsule()
                        .fill(accent.opacity(0.28))
                        .frame(height: 2)
                    Spacer(minLength: 16)
                }
                .padding(.bottom, 3)
            }
        }
        .background(
            isHovered || isKeyboardHighlighted
                ? surface.cardHoverFill
                : (bundle.isExpanded ? accent.opacity(0.13) : surface.cardFill.opacity(1.18)),
            in: cardShape
        )
        .overlay(alignment: .leading) {
            if bundle.isExpanded {
                Rectangle()
                    .fill(accent.opacity(0.85))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if bundle.cardPosition == .middle || bundle.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.75)
                    .padding(.leading, 12)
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

// MARK: - Entry Row (Row-Local Hover & Seamless Card Corners)

struct HistoryTimelineEntryRowView: View {
    let item: HistoryTimelineEntryItem
    let surface: LibraryDrawerSurfacePalette
    let isArchiveTab: Bool
    let isOrganizeMode: Bool
    let isSelected: Bool
    let isKeyboardHighlighted: Bool
    let contextTheme: @MainActor () -> ThemedContextMenuTheme
    let onOpen: (Bool) -> Void
    let onToggleSelect: () -> Void
    let onToggleArchive: () -> Void
    let onDelete: () -> Void
    let onCopyURL: () -> Void

    @State private var isHovered: Bool = false

    private let axisWidth: CGFloat = 26
    private let cardCornerRadius: CGFloat = 14

    private var isBundledChild: Bool {
        item.bundleID != nil
    }

    private var cardShape: UnevenRoundedRectangle {
        let top: CGFloat = (item.cardPosition == .single || item.cardPosition == .first) ? cardCornerRadius : 0
        let bottom: CGFloat = (item.cardPosition == .single || item.cardPosition == .last) ? cardCornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    private var rowBackground: Color {
        if isSelected {
            return surface.cardSelectedFill
        }
        if isKeyboardHighlighted {
            return surface.accentColor.opacity(0.18)
        }
        if isHovered {
            return surface.cardHoverFill
        }
        if isBundledChild {
            return Color.black.opacity(0.16)
        }
        return surface.cardFill
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            cardContentColumn
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timelineAxisColumn: some View {
        let selfRGBA = item.spaceBadge.accentColor
        let dotColor = selfRGBA.color

        return GeometryReader { geo in
            let midX = geo.size.width * 0.5
            let midY = geo.size.height * 0.5

            ZStack {
                if item.topConnector != .none {
                    let topShape: TimelineGradientShape = (item.topConnector == .solid && item.topConnectorNeedsGradient)
                        ? .sharpFromTopEdge
                        : .uniform
                    let topEdgeColor = (topShape == .sharpFromTopEdge)
                        ? item.topConnectorColor.blended(with: selfRGBA, fraction: 0.5)
                        : (item.topConnector == .dashed ? item.topConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: item.topConnector,
                        topRGBA: topEdgeColor,
                        bottomRGBA: item.topConnector == .dashed ? item.topConnectorColor : selfRGBA,
                        transitionShape: topShape
                    )
                    .frame(width: 2, height: midY)
                    .position(x: midX, y: midY * 0.5)
                }

                if item.bottomConnector != .none {
                    let bottomShape: TimelineGradientShape = (item.bottomConnector == .solid && item.bottomConnectorNeedsGradient)
                        ? .sharpToBottomEdge
                        : .uniform
                    let bottomEdgeColor = (bottomShape == .sharpToBottomEdge)
                        ? selfRGBA.blended(with: item.bottomConnectorColor, fraction: 0.5)
                        : (item.bottomConnector == .dashed ? item.bottomConnectorColor : selfRGBA)

                    HistoryTimelineSegmentLine(
                        style: item.bottomConnector,
                        topRGBA: item.bottomConnector == .dashed ? item.bottomConnectorColor : selfRGBA,
                        bottomRGBA: bottomEdgeColor,
                        transitionShape: bottomShape
                    )
                    .frame(width: 2, height: geo.size.height - midY)
                    .position(x: midX, y: midY + (geo.size.height - midY) * 0.5)
                }

                Circle()
                    .fill(dotColor.opacity(isBundledChild ? 0.72 : 1.0))
                    .frame(width: isBundledChild ? 6 : 9.5, height: isBundledChild ? 6 : 9.5)
                    .shadow(color: dotColor.opacity(item.spaceBadge.isDeletedSpace ? 0.15 : 0.42), radius: isBundledChild ? 2 : 4)
                    .position(x: midX, y: midY)
            }
        }
        .frame(width: axisWidth)
    }

    private var cardContentColumn: some View {
        HStack(spacing: 9) {
            if isOrganizeMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? surface.accentColor : .white.opacity(0.38))
            }

            Text(item.timeLabel)
                .font(.system(size: isBundledChild ? 11.5 : 12, weight: .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(0.50))
                .frame(width: 38, alignment: .leading)

            ZStack {
                RoundedRectangle(cornerRadius: isBundledChild ? 6.5 : 8, style: .continuous)
                    .fill(Color.white.opacity(0.95))
                    .frame(width: isBundledChild ? 22 : 28, height: isBundledChild ? 22 : 28)
                    .shadow(color: .black.opacity(0.20), radius: 1.5, y: 1)

                FaviconView(
                    host: item.host,
                    fallbackText: item.displayTitle,
                    size: isBundledChild ? 14 : 17,
                    isDarkBackground: false
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .font(.system(size: isBundledChild ? 12.5 : 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.93))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(isHovered || isBundledChild ? item.displayPath : item.displayDomain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isHovered ? Color.white.opacity(0.68) : Color.white.opacity(0.46))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isOrganizeMode && isHovered {
                hoverActionButtons
            } else {
                HStack(spacing: 6) {
                    if item.entry.isArchived {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                            .help("アーカイブ済み")
                    }

                    if !isBundledChild {
                        HistoryTrailingSpaceBadgeView(badge: item.spaceBadge)
                            .frame(width: HistoryTimelineStyle.spaceBadgeSlotWidth, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.leading, isBundledChild ? 18 : 12)
        .padding(.trailing, 12)
        .padding(.vertical, isBundledChild ? 8 : 10)
        .background(rowBackground, in: cardShape)
        .overlay(alignment: .leading) {
            if isBundledChild {
                Rectangle()
                    .fill(item.spaceBadge.accentColor.color.opacity(0.70))
                    .frame(width: 2.5)
            }
        }
        .overlay(alignment: .top) {
            if item.cardPosition == .middle || item.cardPosition == .last {
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 0.75)
                    .padding(.leading, isBundledChild ? 18 : 12)
            }
        }
        .overlay {
            if isKeyboardHighlighted {
                cardShape
                    .strokeBorder(surface.accentColor.opacity(0.65), lineWidth: 1)
            }
        }
        .contentShape(cardShape)
        .onTapGesture {
            if isOrganizeMode {
                onToggleSelect()
            } else {
                let openInBackground = NSEvent.modifierFlags.contains(.command)
                onOpen(!openInBackground)
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .themedContextMenu(
            theme: contextTheme,
            entries: {
                var entries: [ThemedContextMenuEntry] = [
                    .item("新しいタブで開く", systemImage: "plus.rectangle") {
                        onOpen(true)
                    },
                    .item("バックグラウンドで開く", systemImage: "rectangle.stack") {
                        onOpen(false)
                    },
                    .item("URL をコピー", systemImage: "link") {
                        onCopyURL()
                    },
                    .divider
                ]
                if item.entry.isArchived {
                    entries.append(.item("アーカイブを解除", systemImage: "archivebox") {
                        onToggleArchive()
                    })
                } else {
                    entries.append(.item("アーカイブに追加", systemImage: "archivebox.fill") {
                        onToggleArchive()
                    })
                }
                entries.append(.item("履歴から削除", systemImage: "trash", isDestructive: true) {
                    onDelete()
                })
                return entries
            }
        )
    }

    private var hoverActionButtons: some View {
        HStack(spacing: 6) {
            Button {
                onCopyURL()
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("URL をコピー")

            Button {
                onToggleArchive()
            } label: {
                Image(systemName: item.entry.isArchived ? "archivebox.fill" : "archivebox")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                    .frame(width: 26, height: 26)
                    .background(
                        HistoryTimelineStyle.archiveOrange.opacity(item.entry.isArchived ? 0.28 : 0.16),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(item.entry.isArchived ? "アーカイブを解除" : "アーカイブに追加")

            if isArchiveTab {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(red: 1.0, green: 0.54, blue: 0.54))
                        .frame(width: 26, height: 26)
                        .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("履歴から完全に削除")
            }
        }
    }
}

struct HistoryTrailingSpaceBadgeView: View {
    let badge: HistorySpaceBadge

    var body: some View {
        if !badge.name.isEmpty {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(badge.accentColor.color)
                    .frame(width: 5.5, height: 5.5)
                Text(badge.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(
                badge.isDeletedSpace
                    ? Color.white.opacity(0.55)
                    : badge.accentColor.color.opacity(0.96)
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                badge.accentColor.color.opacity(badge.isDeletedSpace ? 0.14 : 0.15),
                in: Capsule()
            )
        }
    }
}

// MARK: - Vertical Timeline Connector Segment (Solid / Sharp-Edge Gradient / Dashed >= 10m)

internal enum TimelineGradientShape {
    case uniform
    /// Holds `topRGBA` until near the bottom tip (0.66), then transitions sharply to `bottomRGBA`.
    case sharpToBottomEdge
    /// Transitions sharply from `topRGBA` at the top tip (0.0 -> 0.34), then holds `bottomRGBA`.
    case sharpFromTopEdge
    /// Holds `topRGBA` -> sharp transition around center (0.34 -> 0.66) -> holds `bottomRGBA`.
    case sharpCenter
}

internal struct HistoryTimelineSegmentLine: View {
    let style: HistoryTimelineConnectorStyle
    let topRGBA: RGBAColor
    let bottomRGBA: RGBAColor
    let transitionShape: TimelineGradientShape

    var body: some View {
        Canvas { context, size in
            guard style != .none else { return }
            var path = Path()
            let x = size.width * 0.5
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))

            let opacity: Double = (style == .dashed) ? 0.55 : 0.84
            let topColor = topRGBA.color.opacity(opacity)
            let bottomColor = bottomRGBA.color.opacity(opacity)

            let strokeStyle: StrokeStyle
            switch style {
            case .solid:
                strokeStyle = StrokeStyle(lineWidth: 1.7, lineCap: .butt)
            case .dashed:
                strokeStyle = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3.5, 4.0])
            case .none:
                return
            }

            let shading: GraphicsContext.Shading
            if style == .dashed || transitionShape == .uniform || topRGBA == bottomRGBA {
                shading = .color(topColor)
            } else {
                let stops: [Gradient.Stop]
                switch transitionShape {
                case .sharpToBottomEdge:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: topColor, location: 0.66),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .sharpFromTopEdge:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: bottomColor, location: 0.34),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .sharpCenter:
                    stops = [
                        .init(color: topColor, location: 0.0),
                        .init(color: topColor, location: 0.34),
                        .init(color: bottomColor, location: 0.66),
                        .init(color: bottomColor, location: 1.0)
                    ]
                case .uniform:
                    stops = [.init(color: topColor, location: 0.0), .init(color: bottomColor, location: 1.0)]
                }

                shading = .linearGradient(
                    Gradient(stops: stops),
                    startPoint: CGPoint(x: x, y: 0),
                    endPoint: CGPoint(x: x, y: size.height)
                )
            }

            context.stroke(path, with: shading, style: strokeStyle)
        }
        .allowsHitTesting(false)
    }
}
