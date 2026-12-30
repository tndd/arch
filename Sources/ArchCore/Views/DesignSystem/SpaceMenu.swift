import SwiftUI

@MainActor
enum SpaceMenu {
    static func entries(store: BrowserStore, header: Bool) -> [ThemedContextMenuEntry] {
        let id = store.activeSpaceID
        var items: [ThemedContextMenuEntry] = [
            .item(L10n.string("menu.newFolder"), systemImage: "folder.badge.plus") {
                store.beginNewFolderInline(parentFolderID: nil)
            }
        ]
        if !header {
            items.append(.item(L10n.string("menu.newTab"), systemImage: "plus") {
                store.presentCommandBar(mode: .newTab)
            })
        }
        items += [
            .item(L10n.string("menu.newSpace"), systemImage: "plus.square.on.square") {
                store.editingSpaceID = nil
                store.isSpaceEditorPresented = true
            },
            .divider
        ]
        items += management(store: store, id: id, includeRemoval: header, includeFlow: true)
        return items
    }

    static func management(store: BrowserStore, id: UUID, includeRemoval: Bool = true,
                           includeFlow: Bool = false) -> [ThemedContextMenuEntry] {
        var items: [ThemedContextMenuEntry] = [
            .item(L10n.string("context.editSpace"), systemImage: "slider.horizontal.3") {
                store.editingSpaceID = id
                store.isSpaceEditorPresented = true
            }
        ]
        if includeFlow && !store.activeSpace.todayTabs.isEmpty {
            items.append(.item(L10n.string("menu.clearFlowTabs"), systemImage: "wind") {
                store.clearTodayTabs()
            })
        }
        if includeRemoval && store.activeSpaces.count > 1 {
            items += [
                .divider,
                .item(L10n.string("context.archiveSpace"), systemImage: "archivebox") { store.archiveSpace(id) },
                .item(L10n.string("context.deleteSpace"), systemImage: "trash", isDestructive: true) { store.deleteSpace(id) }
            ]
        }
        return items
    }
}
