import AppKit
import SwiftUI

extension LibraryDrawerView {
    // MARK: - Spaces Management Panel (Active Spaces + Archived Spaces)

    internal var spacesLibraryPanel: some View {
        let activeList = store.activeSpaces
        let archivedList = store.archivedSpaces
        let displayedSpaces = showArchivedSpaces ? archivedList : activeList

        return VStack(alignment: .leading, spacing: 0) {
            // Top bar with Active / Archived switcher
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    spaceSegmentButton(
                        title: "アクティブ (\(activeList.count))",
                        isSelected: !showArchivedSpaces
                    ) {
                        showArchivedSpaces = false
                    }

                    spaceSegmentButton(
                        title: "アーカイブ済み (\(archivedList.count))",
                        isSelected: showArchivedSpaces
                    ) {
                        showArchivedSpaces = true
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 14)

            if displayedSpaces.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: showArchivedSpaces ? "archivebox" : "rectangle.on.rectangle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(showArchivedSpaces ? "アーカイブ済みのスペースはありません" : "スペースがありません")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                    if showArchivedSpaces {
                        Text("スペースカードの「•••」メニューからスペースをアーカイブして保管できます。")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .center, spacing: 18) {
                        ForEach(displayedSpaces) { space in
                            spaceOverviewCard(space)
                        }

                        if !showArchivedSpaces {
                            // Arc-style round blue "+" button to create a new Space
                            Button {
                                store.editingSpaceID = nil
                                store.isSpaceEditorPresented = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(Color(red: 0.27, green: 0.42, blue: 0.64), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("新しいスペースを作成 (⌘⇧N)")
                            .padding(.trailing, 18)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 22)
                }
            }
        }
    }

    private func spaceSegmentButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func spaceOverviewCard(_ space: Space) -> some View {
        let isActiveSpace = !space.isArchived && store.activeSpaceID == space.id
        let activeIDs = store.activeSpaces.map(\.id)
        let activePos = activeIDs.firstIndex(of: space.id)

        return VStack(alignment: .leading, spacing: 0) {
            // Card Header
            HStack(spacing: 8) {
                Image(systemName: space.iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))

                Text(space.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)

                if space.isArchived {
                    Text("Archived")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }

                Spacer()

                Button {
                    store.editingSpaceID = space.id
                    store.isSpaceEditorPresented = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("スペースを編集")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                if !space.isArchived {
                    store.selectSpace(space.id)
                    closeDrawer()
                }
            }

            // Card Content: Favorites, Pinned, Folders, Divider, Today
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    if !space.favoriteTabs.isEmpty {
                        ForEach(space.favoriteTabs) { tab in
                            spaceCardTabRow(tab: tab, space: space, indent: 0)
                        }
                    }

                    ForEach(space.topLevelPinnedTabs) { tab in
                        spaceCardTabRow(tab: tab, space: space, indent: 0)
                    }

                    ForEach(space.childFolders(of: nil)) { folder in
                        SpaceCardFolderTreeView(
                            store: store,
                            folder: folder,
                            space: space,
                            depth: 0,
                            onSelectTab: { selectedTab in
                                if space.isArchived {
                                    store.unarchiveSpace(space.id, activate: true)
                                }
                                store.selectTab(selectedTab.id, inSpaceID: space.id)
                                closeDrawer()
                            }
                        )
                    }

                    if !space.todayTabs.isEmpty {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: 1)
                            .padding(.vertical, 6)

                        ForEach(space.todayTabs) { tab in
                            spaceCardTabRow(tab: tab, space: space, indent: 0)
                        }
                    }

                    if space.tabs.isEmpty && space.folders.isEmpty {
                        Text("タブがありません")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.4))
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }

            // Card Footer
            HStack(spacing: 8) {
                if space.isArchived {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.unarchiveSpace(space.id, activate: true)
                            showArchivedSpaces = false
                        }
                    } label: {
                        Label("復元する", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button(role: .destructive) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.deleteSpace(space.id)
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("完全に削除")
                } else {
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.moveSpace(space.id, offset: -1)
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity((activePos ?? 0) > 0 ? 0.65 : 0.22))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .disabled((activePos ?? 0) == 0)
                        .help("左へ移動")

                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                store.moveSpace(space.id, offset: 1)
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity((activePos ?? 0) < activeIDs.count - 1 ? 0.65 : 0.22))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .disabled((activePos ?? 0) >= activeIDs.count - 1)
                        .help("右へ移動")
                    }

                    Spacer()

                    Menu {
                        Button("スペースを開く") {
                            store.selectSpace(space.id)
                            closeDrawer()
                        }
                        Button("スペースを編集…") {
                            store.editingSpaceID = space.id
                            store.isSpaceEditorPresented = true
                        }
                        if store.activeSpaces.count > 1 {
                            Divider()
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    store.archiveSpace(space.id)
                                }
                            } label: {
                                Label("スペースをアーカイブ", systemImage: "archivebox")
                            }
                            Button("スペースを削除", role: .destructive) {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    store.deleteSpace(space.id)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 26, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.14))
        }
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: space.isArchived
                    ? [Color(.sRGB, red: 0.20, green: 0.20, blue: 0.22, opacity: 0.92), Color(.sRGB, red: 0.16, green: 0.16, blue: 0.18, opacity: 0.92)]
                    : [space.primaryColor.color.opacity(0.88), space.secondaryColor.color.opacity(0.82)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isActiveSpace ? Color.white.opacity(0.28) : Color.white.opacity(0.08), lineWidth: isActiveSpace ? 1.5 : 1)
        )
    }

    private func spaceCardTabRow(tab: BrowserTab, space: Space, indent: Int) -> some View {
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
        .padding(.leading, CGFloat(6 + indent * 14))
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            if space.isArchived {
                store.unarchiveSpace(space.id, activate: true)
            }
            store.selectTab(tab.id, inSpaceID: space.id)
            closeDrawer()
        }
    }

}
