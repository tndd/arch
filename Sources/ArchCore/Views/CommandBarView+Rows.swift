import AppKit
import SwiftUI

extension CommandBarView {
    internal func modePillBadge(_ mode: CommandBarSpecialMode) -> some View {
        let accent = modeAccentColor(mode)
        return HStack(spacing: 6) {
            Image(systemName: mode.iconName)
                .font(.system(size: 12, weight: .semibold))
            Text(mode.title)
                .font(store.appearanceSettings.uiFont(size: 13, role: .emphasis))
            Button {
                returnToMode(.search)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .opacity(0.75)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(accent.opacity(0.22), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(accent.opacity(0.62), lineWidth: 0.9)
        )
    }

    @ViewBuilder
    internal func suggestionRow(_ suggestion: CommandSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 13) {
            switch suggestion {
            case .openURL(_, let displayURL):
                Image(systemName: "globe")
                    .font(.system(size: 16.5))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(displayURL)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 10)

                trailingPill(label: store.commandBarMode == .editCurrentURL ? L10n.string("commandBar.goToURL") : L10n.string("commandBar.openURL"), isSelected: isSelected)

            case .searchWeb(let text):
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(text)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)

                trailingPill(label: L10n.string("commandBar.searchGoogle"), isSelected: isSelected)

            case .switchTab(let space, let tab, let folderName):
                FaviconView(
                    host: URLResolver.host(for: tab.url),
                    iconURL: tab.faviconURL,
                    fallbackText: tab.displayTitle,
                    size: 20,
                    isDarkBackground: true
                )
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.displayTitle)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: isSelected ? .emphasis : .body))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    let subtitle = folderName.map { L10n.tr("\(tab.displayHost) ・ \($0)") } ?? tab.displayHost
                    Text(subtitle)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                let badge: String = {
                    if store.commandBarMode == .splitView { return L10n.tr("右に並べる") }
                    if tab.isFavorite { return L10n.string("commandBar.switchGridTile") }
                    if tab.isPinned && space.id != store.activeSpaceID { return L10n.tr("ストック (\(space.name))") }
                    if tab.isPinned { return L10n.tr("ストック") }
                    if space.id != store.activeSpaceID { return "\(L10n.string("commandBar.switchTab")) (\(space.name))" }
                    return L10n.string("commandBar.switchTab")
                }()
                trailingPill(label: badge, isSelected: isSelected)

            case .openHistory(let entry, let spaceBadge):
                Image(systemName: entry.isArchived ? "archivebox.fill" : "clock.arrow.circlepath")
                    .font(.system(size: 15.5))
                    .foregroundStyle(
                        entry.isArchived
                            ? (isSelected ? .white : Self.archiveOrange)
                            : (isSelected ? .white : .secondary)
                    )
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: isSelected ? .emphasis : .body))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    let hostText = spaceBadge.map { L10n.tr("\(entry.displayHost) ・ \($0.name)") } ?? entry.displayHost
                    Text(hostText)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                trailingPill(label: entry.isArchived ? L10n.tr("アーカイブ") : L10n.string("commandBar.history"), isSelected: isSelected)

            case .selectMode(let mode):
                let accent = modeAccentColor(mode)
                Image(systemName: mode.iconName)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : accent)
                    .frame(width: 26, height: 26)
                    .background(
                        isSelected ? Color.white.opacity(0.18) : accent.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 7)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.title)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: .emphasis))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.94))
                        .lineLimit(1)
                    Text(mode.subtitle)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.78) : .secondary.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                trailingPill(label: L10n.tr("モードを開く"), isSelected: isSelected)

            case .calculation(let expr, let formatted, _):
                Image(systemName: "equal.square.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? .white : modeAccentColor(.calc))
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(formatted)
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.96))
                        .lineLimit(1)
                    Text(expr)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                trailingPill(label: L10n.tr("結果をコピー"), isSelected: isSelected)

            case .action(_, let title, _, let icon, _):
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(title)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isSelected ? Self.arcSelectionBlue : .clear)
        )
    }

    internal func trailingPill(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(store.appearanceSettings.uiFont(size: 14.5, role: isSelected ? .emphasis : .body))
                .foregroundStyle(isSelected ? .white.opacity(0.95) : .secondary.opacity(0.75))

            Image(systemName: "arrow.right")
                .font(store.appearanceSettings.uiSymbolFont(size: 13, role: .label))
                .foregroundStyle(isSelected ? Self.arcSelectionBlue : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    isSelected ? Color.white : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 7)
                )
        }
    }
}
