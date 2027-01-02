import AppKit
import SwiftUI

extension SidebarView {
    internal func bottomArcBar(palette: SidebarThemePalette) -> some View {
        ZStack {
            if Self.shouldShowSpaceIndicator(activeSpaceCount: store.activeSpaceOutlines.count) {
                let activeSpaces = store.activeSpaceOutlines
                let count = activeSpaces.count
                let activeIndex = activeSpaces.firstIndex(where: { $0.id == store.activeSpaceID }) ?? 0
                let totalWidth = SpaceIndicatorLayout.totalWidth(count: count)
                ZStack(alignment: .leading) {
                    SidebarSpaceIndicatorMarksView(
                        swipe: swipe,
                        spaceIDs: activeSpaces.map(\.id),
                        activeID: store.activeSpaceID,
                        palette: palette
                    )
                    .frame(width: totalWidth, height: SpaceIndicatorLayout.barHeight)

                    // クリック・右クリック用ヒット領域
                    HStack(spacing: SpaceIndicatorLayout.slotSpacing) {
                        ForEach(Array(activeSpaces.enumerated()), id: \.element.id) { index, space in
                            let slotW = SpaceIndicatorLayout.slotWidth(at: index, activeIndex: activeIndex)
                            Button {
                                store.selectSpace(space.id)
                            } label: {
                                Color.clear
                                    .frame(width: slotW, height: SpaceIndicatorLayout.barHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("\(space.name) (Isolated Cookies)")
                            .themedContextMenu(
                                theme: { ThemedContextMenuTheme.from(store: store) },
                                entries: {
                                    var items: [ThemedContextMenuEntry] = [
                                        .item(L10n.string("context.editSpace"), systemImage: "slider.horizontal.3") {
                                            store.editingSpaceID = space.id
                                            store.isSpaceEditorPresented = true
                                        }
                                    ]
                                    if store.activeSpaceOutlines.count > 1 {
                                        items.append(.divider)
                                        items.append(
                                            .item(L10n.string("context.archiveSpace"), systemImage: "archivebox") {
                                                store.archiveSpace(space.id)
                                            }
                                        )
                                        items.append(
                                            .item(L10n.string("context.deleteSpace"), systemImage: "trash", isDestructive: true) {
                                                store.deleteSpace(space.id)
                                            }
                                        )
                                    }
                                    return items
                                }
                            )
                        }
                    }
                }
                .frame(width: totalWidth, height: SpaceIndicatorLayout.barHeight, alignment: .leading)
                .padding(.horizontal, 28)
            }

            HStack(spacing: 4) {
                SidebarLibraryDrawerButtonView(store: store, uiScale: uiScale, palette: palette)

                if store.chrome.hasDownloads {
                    Button {
                        store.openDownloadsLibrary()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: store.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(store.appearanceSettings.uiSymbolFont(size: 12 * uiScale, role: .emphasis))
                                .foregroundStyle(store.activeDownloadCount > 0 ? Color.accentColor : palette.secondaryText)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                            if store.activeDownloadCount > 0 {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: -1, y: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("sidebar.help.downloads"))
                }

                Spacer()

                Button {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                        .font(store.appearanceSettings.uiSymbolFont(size: 12.5 * uiScale, role: .emphasis))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("sidebar.help.newSpace"))
            }
        }
        .frame(height: 24)
        .padding(.horizontal, 2)
        .background(WindowDragRegionView())
    }
}
