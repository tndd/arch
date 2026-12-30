import AppKit
import SwiftUI

/// Space-tinted dark surface palette shared by the Library drawer so the slide-out panel
/// blends naturally with the active Space's theme color (#145).
internal struct LibraryDrawerSurfacePalette {
    let backgroundTop: Color
    let backgroundBottom: Color
    let railBackground: Color
    let cardFill: Color
    let cardHoverFill: Color
    let cardSelectedFill: Color
    let searchBackground: Color
    let accentColor: Color

    static func forSpace(_ space: Space) -> LibraryDrawerSurfacePalette {
        let primary = space.primaryColor
        let secondary = space.secondaryColor
        let accent = HistorySpaceBadge.vividAccent(for: space).color

        func mixDark(_ c: RGBAColor, base: (Double, Double, Double), tintWeight: Double) -> Color {
            let r = base.0 * (1 - tintWeight) + c.red * tintWeight
            let g = base.1 * (1 - tintWeight) + c.green * tintWeight
            let b = base.2 * (1 - tintWeight) + c.blue * tintWeight
            return Color(.sRGB, red: min(1, max(0, r)), green: min(1, max(0, g)), blue: min(1, max(0, b)), opacity: 0.985)
        }

        let isAchromatic = primary.chroma <= 0.06 && secondary.chroma <= 0.06
        let tintWeight = isAchromatic ? 0.14 : 0.34

        return LibraryDrawerSurfacePalette(
            backgroundTop: mixDark(secondary, base: (0.11, 0.12, 0.17), tintWeight: tintWeight),
            backgroundBottom: mixDark(primary, base: (0.085, 0.095, 0.14), tintWeight: tintWeight * 0.9),
            railBackground: mixDark(primary, base: (0.075, 0.082, 0.12), tintWeight: tintWeight * 0.78),
            cardFill: Color.white.opacity(isAchromatic ? 0.068 : 0.082),
            cardHoverFill: Color.white.opacity(0.125),
            cardSelectedFill: accent.opacity(0.20),
            searchBackground: Color.black.opacity(0.30),
            accentColor: accent
        )
    }
}

public struct LibraryDrawerView: View {
    @Bindable public var store: BrowserStore
    @State internal var showArchivedSpaces: Bool = false
    @State internal var activityDayStamps: [String] = []
    @State internal var selectedActivityDay: String?
    @State internal var diagnosticsOnly = false
    @State internal var activityEvents: [BehaviorLogEvent] = []

    public init(store: BrowserStore) {
        self.store = store
    }

    private var drawerWidth: CGFloat {
        switch store.activeLibrarySection {
        case .history: return 510
        case .downloads: return 460
        case .spaces, .activity: return 760
        }
    }

    private var surfacePalette: LibraryDrawerSurfacePalette {
        LibraryDrawerSurfacePalette.forSpace(store.activeSpace)
    }

    public var body: some View {
        let surface = surfacePalette

        HStack(spacing: 0) {
            leftNavRail(surface: surface)

            Divider()
                .opacity(0.22)

            Group {
                switch store.activeLibrarySection {
                case .spaces:
                    spacesLibraryPanel
                case .history:
                    HistoryTimelinePanelView(
                        store: store,
                        surface: surface,
                        onClose: { closeDrawer() }
                    )
                case .downloads:
                    downloadsLibraryPanel
                case .activity:
                    activityLibraryPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: drawerWidth)
        .background {
            LinearGradient(
                colors: [surface.backgroundTop, surface.backgroundBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .shadow(color: .black.opacity(0.42), radius: 22, x: 6)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.white.opacity(0.11))
                .frame(width: 1)
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.16), value: store.activeLibrarySection)
        .onKeyPress(.escape) {
            closeDrawer()
            return .handled
        }
    }

    // MARK: - Left Navigation Rail

    private func leftNavRail(surface: LibraryDrawerSurfacePalette) -> some View {
        VStack(spacing: 10) {
            Spacer()
                .frame(height: 44)

            railButton(
                section: .spaces,
                icon: "rectangle.on.rectangle",
                label: "スペース",
                accentColor: surface.accentColor
            )

            railButton(
                section: .history,
                icon: "clock.arrow.circlepath",
                label: "履歴",
                accentColor: surface.accentColor
            )

            railButton(
                section: .downloads,
                icon: "arrow.down.circle",
                label: "ダウンロード",
                badgeCount: store.activeDownloadCount,
                accentColor: surface.accentColor
            )

            railButton(
                section: .activity,
                icon: "waveform.path.ecg",
                label: "アクティビティ",
                accentColor: surface.accentColor
            )

            Spacer()

            HStack(spacing: 8) {
                Button {
                    closeDrawer()
                } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("閉じる (Esc)")
            }
            .padding(.bottom, 12)
        }
        .frame(width: 82)
        .background(surface.railBackground)
    }

    private func railButton(
        section: LibrarySection,
        icon: String,
        label: String,
        badgeCount: Int = 0,
        accentColor: Color
    ) -> some View {
        let isSelected = store.activeLibrarySection == section

        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                store.activeLibrarySection = section
            }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(isSelected ? accentColor : Color.white.opacity(0.62))
                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                            .offset(x: 8, y: -4)
                    }
                }
                Text(label)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
            }
            .frame(width: 68, height: 64)
            .background(
                isSelected ? Color.white.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    internal func closeDrawer() {
        store.isHistoryDrawerPresented = false
    }
}

internal struct SpaceCardFolderTreeView: View {
    let store: BrowserStore
    let folder: TabFolder
    let space: Space
    let depth: Int
    let onSelectTab: (BrowserTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ArcFolderIconView(isOpen: true, size: 17)
                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(6 + depth * 14))
            .padding(.vertical, 4)

            ForEach(space.tabs(inFolder: folder.id)) { tab in
                HStack(spacing: 9) {
                    FaviconView(
                        host: URLResolver.host(for: tab.url),
                        iconURL: tab.faviconURL,
                        fallbackText: tab.displayTitle,
                        size: 15,
                        isDarkBackground: true
                    )
                    Text(tab.displayTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(6 + (depth + 1) * 14))
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .onTapGesture {
                    onSelectTab(tab)
                }
            }

            ForEach(space.childFolders(of: folder.id)) { sub in
                SpaceCardFolderTreeView(
                    store: store,
                    folder: sub,
                    space: space,
                    depth: depth + 1,
                    onSelectTab: onSelectTab
                )
            }
        }
    }
}
