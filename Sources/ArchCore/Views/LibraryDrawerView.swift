import AppKit
import SwiftUI

public struct LibraryDrawerView: View {
    @Bindable public var store: BrowserStore
    @State internal var historySearchQuery: String = ""
    @State internal var historyFilter: HistoryDateFilter = .all
    @State internal var hoveredHistoryID: UUID?
    @State internal var showArchivedSpaces: Bool = false
    @State internal var activityDayStamps: [String] = []
    @State internal var selectedActivityDay: String?
    @State internal var activityEvents: [BehaviorLogEvent] = []
    @FocusState internal var isHistorySearchFocused: Bool

    internal enum HistoryDateFilter: String, CaseIterable, Identifiable {
        case all = "すべて"
        case today = "今日"
        case yesterday = "昨日"
        case earlier = "以前"
        var id: String { rawValue }
    }

    public init(store: BrowserStore) {
        self.store = store
    }

    private var drawerWidth: CGFloat {
        // Activity gets the wide (Spaces-class) width so a full day of events
        // can be scanned by time without wrapping every row.
        store.activeLibrarySection == .history ? 460 : 760
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftNavRail

            Divider()
                .opacity(0.25)

            Group {
                switch store.activeLibrarySection {
                case .spaces:
                    spacesLibraryPanel
                case .history:
                    historyLibraryPanel
                case .activity:
                    activityLibraryPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: drawerWidth)
        .background(Color(.sRGB, red: 0.13, green: 0.13, blue: 0.15, opacity: 0.98))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.white.opacity(0.10))
                .frame(width: 1)
        }
        .shadow(color: .black.opacity(0.42), radius: 26, x: 8)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: store.activeLibrarySection)
        .onKeyPress(.escape) {
            closeDrawer()
            return .handled
        }
    }

    // MARK: - Left Navigation Rail (Matches Arc Library Screenshot)

    private var leftNavRail: some View {
        VStack(spacing: 10) {
            Spacer()
                .frame(height: 44)

            railButton(
                section: .spaces,
                icon: "rectangle.on.rectangle",
                label: "スペース"
            )

            railButton(
                section: .history,
                icon: "archivebox",
                label: "履歴"
            )

            railButton(
                section: .activity,
                icon: "waveform.path.ecg",
                label: "アクティビティ"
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
        .background(Color(.sRGB, red: 0.17, green: 0.17, blue: 0.19, opacity: 0.98))
    }

    private func railButton(section: LibrarySection, icon: String, label: String) -> some View {
        let isSelected = store.activeLibrarySection == section

        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                store.activeLibrarySection = section
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(isSelected ? Color(red: 0.56, green: 0.72, blue: 1.0) : Color(red: 0.50, green: 0.65, blue: 0.90).opacity(0.85))
                Text(label)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
            }
            .frame(width: 66, height: 64)
            .background(
                isSelected ? Color.white.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 11)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }

    internal func closeDrawer() {
        withAnimation(.easeInOut(duration: 0.2)) {
            store.isHistoryDrawerPresented = false
        }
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
