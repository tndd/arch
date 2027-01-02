import AppKit
import SwiftUI

internal enum SidebarTabContextMenuBuilder {
    @MainActor
    static func entries(
        store: BrowserStore,
        tab: BrowserTab,
        palette: SidebarThemePalette
    ) -> [ThemedContextMenuEntry] {
        let actionIDs = store.effectiveActionTabIDs(for: tab.id)
        let isBulk = actionIDs.count > 1
        let bulkCount = actionIDs.count

        if isBulk {
            let tabs = actionIDs.compactMap { store.tab(withID: $0) }
            let allPinned = tabs.allSatisfy(\.isPinned)
            let allFavorite = tabs.allSatisfy(\.isFavorite)

            var folderSubItems: [ThemedContextMenuEntry] = [
                .item(L10n.tr("ストックの直下"), systemImage: "tray") {
                    store.moveTabsToPinned(actionIDs, folderID: nil, before: nil)
                }
            ]
            if !store.activeSpace.folders.isEmpty {
                folderSubItems.append(.divider)
                for folder in store.activeSpace.folders {
                    let dot = folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme)
                    folderSubItems.append(
                        .item(folder.name, swatchColor: dot) {
                            store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                        }
                    )
                }
            }
            folderSubItems.append(.divider)
            folderSubItems.append(
                .item(L10n.tr("選択したタブで新規フォルダ…"), systemImage: "folder.badge.plus") {
                    let folder = store.createFolder(name: "", parentFolderID: nil)
                    store.moveTabsToPinned(actionIDs, folderID: folder.id, before: nil)
                    store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
                }
            )

            return [
                .item(
                    allPinned ? L10n.tr("\(bulkCount) 個のタブをストックから外す") : L10n.tr("\(bulkCount) 個のタブをストックに追加"),
                    systemImage: (allPinned ? ArchSymbol.stockRemove : .stock).rawValue
                ) {
                    store.togglePinTabs(actionIDs, pin: !allPinned)
                },
                .item(
                    allFavorite ? L10n.tr("\(bulkCount) 個のタブをグリッドから外す") : L10n.tr("\(bulkCount) 個のタブをグリッドに追加"),
                    systemImage: (allFavorite ? ArchSymbol.gridRemove : .grid).rawValue
                ) {
                    store.toggleFavoriteTabs(actionIDs, favorite: !allFavorite)
                },
                .submenu(L10n.tr("\(bulkCount) 個のタブをフォルダへ移動"), systemImage: "folder", items: folderSubItems),
                .divider,
                .item(L10n.tr("\(bulkCount) 個のタブを閉じる"), systemImage: "xmark", isDestructive: true) {
                    store.deleteTabs(actionIDs)
                }
            ]
        }

        var entries: [ThemedContextMenuEntry] = []

        entries.append(
            .item(L10n.string("context.renameTab"), systemImage: "pencil") {
                store.presentRenameTab(tabID: tab.id)
            }
        )
        if tab.customTitle != nil {
            entries.append(
                .item(L10n.string("context.resetTabName"), systemImage: "arrow.uturn.backward") {
                    store.clearCustomTabTitle(id: tab.id)
                }
            )
        }

        entries.append(.divider)

        entries.append(
            .item(
                tab.isPinned ? L10n.string("context.removeFromStock") : L10n.string("context.addToStock"),
                systemImage: (tab.isPinned ? ArchSymbol.stockRemove : .stock).rawValue,
                shortcutHint: "⌘D"
            ) {
                store.togglePin(tabID: tab.id)
            }
        )
        entries.append(
            .item(
                tab.isFavorite ? L10n.string("context.removeFromGrid") : L10n.string("context.addToGrid"),
                systemImage: (tab.isFavorite ? ArchSymbol.gridRemove : .grid).rawValue
            ) {
                store.toggleFavorite(tabID: tab.id)
            }
        )

        if tab.isFavorite {
            let policies = FavoriteWarmupPolicy.allCases.map { policy in
                ThemedContextMenuEntry.item(policy.localizedTitle, isChecked: tab.resolvedWarmupPolicy == policy) {
                    store.warmup.setFavoriteWarmupPolicy(policy, forTabID: tab.id)
                }
            }
            entries.append(.submenu(L10n.tr("バックグラウンド暖気"), systemImage: "flame", items: policies))
        }

        var folderItems: [ThemedContextMenuEntry] = []
        if tab.folderID != nil {
            folderItems.append(
                .item(L10n.string("context.topLevelStock"), systemImage: "tray") {
                    store.moveTab(tab.id, toFolderID: nil)
                }
            )
            folderItems.append(.divider)
        }
        for folder in store.activeSpace.folders {
            let dot = folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme)
            folderItems.append(
                .item(folder.name, swatchColor: dot, isChecked: tab.folderID == folder.id) {
                    store.moveTab(tab.id, toFolderID: folder.id)
                }
            )
        }
        if !store.activeSpace.folders.isEmpty {
            folderItems.append(.divider)
        }
        folderItems.append(
            .item(L10n.string("menu.newFolder"), systemImage: "folder.badge.plus") {
                let folder = store.createFolder(name: "", parentFolderID: nil)
                store.moveTab(tab.id, toFolderID: folder.id)
                store.beginFolderRename(folderID: folder.id, placeholderName: folder.name)
            }
        )
        entries.append(
            .submenu(L10n.string("context.moveToFolder"), systemImage: "folder", items: folderItems)
        )

        if tab.canResetToPinnedURL {
            entries.append(
                .item(
                    L10n.string(tab.isFavorite ? "context.resetToTileURL" : "context.resetToStockURL"),
                    systemImage: "arrow.uturn.left.circle"
                ) {
                    store.resetTabToPinnedURL(tabID: tab.id)
                }
            )
            entries.append(
                .item(
                    L10n.string(tab.isFavorite ? "context.setCurrentAsTileURL" : "context.setCurrentAsStockURL"),
                    systemImage: "pin"
                ) {
                    store.setCurrentPageAsPinnedURL(tabID: tab.id)
                }
            )
        }

        if store.activeSplit?.contains(tab.id) == true {
            entries.append(.item(L10n.tr("分割を解除"), systemImage: "rectangle") { store.closeSplit() })
        } else if let active = store.activeTab, active.id != tab.id {
            entries.append(
                .item(L10n.tr("表示中のタブの右に並べる"), systemImage: "rectangle.split.2x1") { store.openSplit(with: tab.id) }
            )
        }

        if store.isTabLoaded(tab.id) || store.isTabMuted(tab.id) {
            let isMuted = store.isTabMuted(tab.id)
            entries.append(
                .item(
                    isMuted ? L10n.tr("ミュートを解除") : L10n.tr("タブをミュート"),
                    systemImage: isMuted ? "speaker.wave.2" : "speaker.slash"
                ) {
                    store.toggleMuteTab(tab.id)
                }
            )
        }

        var sessionItems: [ThemedContextMenuEntry] = [
            .item(L10n.tr("スペース既定"), isChecked: tab.sessionProfileID == nil) {
                store.setTabSessionProfile(tab.id, profileID: nil)
            }
        ]
        if !store.sessionProfiles.isEmpty {
            sessionItems.append(.divider)
            for profile in store.sessionProfiles {
                sessionItems.append(
                    .item(profile.name, swatchColor: profile.color.color, isChecked: tab.sessionProfileID == profile.id) {
                        store.setTabSessionProfile(tab.id, profileID: profile.id)
                    }
                )
            }
        }
        sessionItems.append(.divider)
        sessionItems.append(
            .item(L10n.tr("新しい独立セッションを割り当て"), systemImage: "person.badge.plus") {
                let profile = store.createSessionProfile()
                store.setTabSessionProfile(tab.id, profileID: profile.id)
            }
        )
        sessionItems.append(
            .item(L10n.tr("新しい独立セッションで複製"), systemImage: "plus.square.on.square") {
                _ = store.duplicateTabInNewSession(tab.id)
            }
        )
        if let profile = store.sessionProfile(for: tab) {
            sessionItems.append(
                .item(L10n.tr("「\(profile.name)」を削除（ログイン情報も消去）"), systemImage: "trash", isDestructive: true) {
                    store.deleteSessionProfile(id: profile.id)
                }
            )
        }
        entries.append(
            .submenu(L10n.tr("セッション"), systemImage: "person.2", items: sessionItems)
        )

        entries.append(.divider)

        entries.append(
            .item(L10n.string("context.copyURL"), systemImage: "link", shortcutHint: "⇧⌘C") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.urlString, forType: .string)
                store.showToast(L10n.string("toast.copiedURL"))
            }
        )
        entries.append(
            .item(L10n.string("context.openInSafari"), systemImage: "safari") {
                if let url = tab.url {
                    _ = MediaCompatibility.openInSafari(url)
                }
            }
        )

        entries.append(.divider)

        if tab.isPinned || tab.isFavorite {
            if store.isTabLoaded(tab.id) {
                entries.append(
                    .item(L10n.string("context.unloadTab"), systemImage: "moon.zzz") {
                        store.closeOrSleepTab(tab.id)
                    }
                )
            }
            entries.append(
                .item(L10n.string("context.deletePermanently"), systemImage: "trash", isDestructive: true) {
                    store.deleteTab(tab.id)
                }
            )
        } else {
            entries.append(
                .item(L10n.string("context.closeTab"), systemImage: "xmark", isDestructive: true) {
                    store.deleteTab(tab.id)
                }
            )
        }

        return entries
    }
}


