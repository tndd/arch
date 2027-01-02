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
                    .fill(Color.drawerInk.opacity(0.11))
                    .frame(height: 1)

                Text(L10n.tr("\(header.count)件"))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.drawerInk.opacity(0.50))
            }
            .padding(.top, header.passThroughConnector == .none ? 4 : 13)
            .padding(.bottom, 8)
        }
        .frame(height: header.passThroughConnector == .none ? 34 : 43)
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
                .frame(maxHeight: .infinity)
        }
        .frame(height: 58)
    }

    private var timelineAxisColumn: some View {
        TimelineAxisColumnView(
            width: axisWidth,
            nodeKind: .bundle,
            nodeRGBA: bundle.spaceBadge.accentColor,
            topConnector: bundle.topConnector,
            bottomConnector: bundle.bottomConnector,
            topConnectorColor: bundle.topConnectorColor,
            bottomConnectorColor: bundle.bottomConnectorColor,
            topConnectorNeedsGradient: bundle.topConnectorNeedsGradient,
            bottomConnectorNeedsGradient: bundle.bottomConnectorNeedsGradient
        )
    }

    private var bundleCardColumn: some View {
        let badge = bundle.spaceBadge
        let accent = badge.accentColor.color

        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(bundle.latestTimeLabel)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundStyle(Color.drawerInk.opacity(0.54))
                    .frame(width: 38, alignment: .leading)

                // Stacked double-plate favicon icon (Google Inbox bundle feel)
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(Color.drawerInk.opacity(0.32))
                        .frame(width: 26, height: 26)
                        .offset(x: 2.5, y: 2.5)

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: 27, height: 27)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5)
                        )

                    FaviconView(
                        host: bundle.host,
                        fallbackText: bundle.displayDomain,
                        size: 16,
                        isDarkBackground: false
                    )
                    // 台座は常に白。頭文字の代わり表示も明るい背景の色にする。
                    .environment(\.colorScheme, .light)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(bundle.leadTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.drawerInk.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(L10n.tr("\(bundle.displayDomain) ・ ほか\(bundle.entries.count - 1)ページ（\(bundle.timeRangeLabel)）"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.drawerInk.opacity(0.54))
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
                    .foregroundStyle(bundle.isExpanded ? Color.drawerInk : Color.drawerAccent(badge.accentColor))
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
                        .help(L10n.tr("まとめてアーカイブ"))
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
                    .fill(Color.drawerInk.opacity(0.06))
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
    let onHoverChange: (Bool) -> Void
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
            return Color.drawerWell.opacity(0.16)
        }
        return surface.cardFill
    }

    var body: some View {
        HStack(spacing: 0) {
            timelineAxisColumn
            cardContentColumn
                .frame(maxHeight: .infinity)
        }
        .frame(height: isBundledChild ? 48 : 54)
    }

    private var timelineAxisColumn: some View {
        TimelineAxisColumnView(
            width: axisWidth,
            nodeKind: isBundledChild ? .bundledChild : .single,
            nodeRGBA: item.spaceBadge.accentColor,
            topConnector: item.topConnector,
            bottomConnector: item.bottomConnector,
            topConnectorColor: item.topConnectorColor,
            bottomConnectorColor: item.bottomConnectorColor,
            topConnectorNeedsGradient: item.topConnectorNeedsGradient,
            bottomConnectorNeedsGradient: item.bottomConnectorNeedsGradient
        )
    }

    private var cardContentColumn: some View {
        HStack(spacing: 9) {
            if isOrganizeMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? surface.accentColor : Color.drawerInk.opacity(0.38))
            }

            Text(item.timeLabel)
                .font(.system(size: isBundledChild ? 11.5 : 12, weight: .regular).monospacedDigit())
                .foregroundStyle(Color.drawerInk.opacity(0.50))
                .frame(width: 38, alignment: .leading)

            ZStack {
                RoundedRectangle(cornerRadius: isBundledChild ? 6.5 : 8, style: .continuous)
                    .fill(Color.white.opacity(0.95))
                    .frame(width: isBundledChild ? 22 : 28, height: isBundledChild ? 22 : 28)
                    .overlay(
                        RoundedRectangle(cornerRadius: isBundledChild ? 6.5 : 8, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                    )

                FaviconView(
                    host: item.host,
                    fallbackText: item.displayTitle,
                    size: isBundledChild ? 14 : 17,
                    isDarkBackground: false
                )
                // 台座は常に白。頭文字の代わり表示も明るい背景の色にする。
                .environment(\.colorScheme, .light)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle)
                    .font(.system(size: isBundledChild ? 12.5 : 13, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.93))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(isHovered || isBundledChild ? item.displayPath : item.displayDomain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isHovered ? Color.drawerInk.opacity(0.68) : Color.drawerInk.opacity(0.46))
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
                            .help(L10n.tr("アーカイブ済み"))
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
                    .fill(Color.drawerInk.opacity(0.05))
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
            onHoverChange(hovering)
        }
    }

    private var hoverActionButtons: some View {
        HStack(spacing: 6) {
            Button {
                onCopyURL()
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(Color.drawerInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.string("context.copyURL"))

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
            .help(item.entry.isArchived ? L10n.tr("アーカイブを解除") : L10n.tr("アーカイブに追加"))

            if isArchiveTab {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.drawerAccent(RGBAColor(red: 1.0, green: 0.54, blue: 0.54)))
                        .frame(width: 26, height: 26)
                        .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("履歴から完全に削除"))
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
                    ? Color.drawerInk.opacity(0.55)
                    : Color.drawerAccent(badge.accentColor).opacity(0.96)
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


