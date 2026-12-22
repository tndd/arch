import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
internal final class SidebarDragSession {
    var draggingTabID: UUID?
    var draggingFolderID: UUID?
    var lastSwapTime: Date = .distantPast
    private var monitorTask: Task<Void, Never>?

    var isDragging: Bool {
        draggingTabID != nil || draggingFolderID != nil
    }

    func beginDraggingTab(_ id: UUID) {
        draggingTabID = id
        draggingFolderID = nil
        startReleaseMonitor()
    }

    func beginDraggingFolder(_ id: UUID) {
        draggingFolderID = id
        draggingTabID = nil
        startReleaseMonitor()
    }

    func canSwapNow() -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastSwapTime) < 0.08 {
            return false
        }
        lastSwapTime = now
        return true
    }

    func endDrag(animated: Bool = true) {
        monitorTask?.cancel()
        monitorTask = nil
        if animated {
            withAnimation(.easeOut(duration: 0.14)) {
                draggingTabID = nil
                draggingFolderID = nil
            }
        } else {
            draggingTabID = nil
            draggingFolderID = nil
        }
    }

    /// Ensures the lifted state always settles even if the user cancels a drag outside the window or via Esc.
    private func startReleaseMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            while !Task.isCancelled {
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self?.endDrag()
                    return
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }
}

internal struct TabLiveReorderDropDelegate: DropDelegate {
    let targetTabID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        guard let sourceID = dragSession.draggingTabID,
              sourceID != targetTabID,
              dragSession.canSwapNow() else {
            return
        }
        let sourceIsFavorite = store.activeSpace.tabs.first(where: { $0.id == sourceID })?.isFavorite == true
        let targetIsFavorite = store.activeSpace.tabs.first(where: { $0.id == targetTabID })?.isFavorite == true
        if sourceIsFavorite && !targetIsFavorite {
            // Avoid LazyVGrid fade-out ghost when moving directly from Favorites onto a Pinned/Today tab
            store.reorderOrMoveTab(sourceID, onto: targetTabID)
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderOrMoveTab(sourceID, onto: targetTabID)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragSession.endDrag()
        return true
    }
}

internal struct FavoritesAreaDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard let sourceID = dragSession.draggingTabID,
              let tab = store.activeSpace.tabs.first(where: { $0.id == sourceID }),
              !tab.isFavorite,
              dragSession.canSwapNow() else {
            return
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            store.moveTabToFavorites(sourceID, before: nil)
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

internal struct PinnedSectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard dragSession.canSwapNow() else { return }
        if let sourceTabID = dragSession.draggingTabID,
           let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
           (!tab.isPinned || tab.isFavorite || tab.folderID != nil) {
            // Avoid LazyVGrid fade-out ghost when moving out of Favorites into Pinned
            if tab.isFavorite {
                store.moveTabToPinned(sourceTabID, folderID: nil, before: nil)
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.moveTabToPinned(sourceTabID, folderID: nil, before: nil)
                }
            }
        } else if let sourceFolderID = dragSession.draggingFolderID,
                  let folder = store.activeSpace.folders.first(where: { $0.id == sourceFolderID }),
                  folder.parentFolderID != nil {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveFolder(sourceFolderID, intoParent: nil)
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

internal struct TodaySectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard let sourceTabID = dragSession.draggingTabID,
              let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
              (tab.isPinned || tab.isFavorite),
              dragSession.canSwapNow() else {
            return
        }
        if tab.isFavorite {
            store.moveTabToToday(sourceTabID, before: nil)
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveTabToToday(sourceTabID, before: nil)
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

internal struct FolderLiveDropDelegate: DropDelegate {
    let targetFolderID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
        guard dragSession.canSwapNow() else { return }

        if let sourceFolderID = dragSession.draggingFolderID,
           sourceFolderID != targetFolderID {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderFolder(sourceFolderID, onto: targetFolderID)
            }
        } else if let sourceTabID = dragSession.draggingTabID,
                  let tab = store.activeSpace.tabs.first(where: { $0.id == sourceTabID }),
                  tab.folderID != targetFolderID {
            if tab.isFavorite {
                store.moveTabToPinned(sourceTabID, folderID: targetFolderID, before: nil)
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.moveTabToPinned(sourceTabID, folderID: targetFolderID, before: nil)
                }
            }
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        dragSession.endDrag()
        return true
    }
}

internal struct SidebarThemePalette {
    let isDarkTheme: Bool
    let primaryText: Color
    let secondaryText: Color
    let surfaceFill: Color
    let activeSurfaceFill: Color

    init(isDarkTheme: Bool) {
        self.isDarkTheme = isDarkTheme
        self.primaryText = isDarkTheme ? .white.opacity(0.92) : .black.opacity(0.88)
        self.secondaryText = isDarkTheme ? .white.opacity(0.56) : .black.opacity(0.54)
        self.surfaceFill = isDarkTheme ? .white.opacity(0.09) : .black.opacity(0.065)
        self.activeSurfaceFill = isDarkTheme ? .white.opacity(0.20) : .white.opacity(0.75)
    }
}
