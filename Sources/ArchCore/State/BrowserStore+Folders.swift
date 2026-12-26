import Foundation
import SwiftUI

extension BrowserStore {
    // MARK: - Folder Management

    public func reorderFolder(_ sourceFolderID: UUID, onto targetFolderID: UUID) {
        guard sourceFolderID != targetFolderID else { return }
        let sIdx = activeSpaceIndex
        guard let originalTargetIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == targetFolderID }) else { return }
        let targetParentID = spaces[sIdx].folders[originalTargetIdx].parentFolderID
        if isFolder(targetFolderID, descendantOf: sourceFolderID, in: spaces[sIdx].folders) {
            return
        }
        guard let srcIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == sourceFolderID }) else { return }
        let movingForward = srcIdx < originalTargetIdx

        var folder = spaces[sIdx].folders.remove(at: srcIdx)
        folder.parentFolderID = targetParentID

        guard let targetIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == targetFolderID }) else {
            spaces[sIdx].folders.append(folder)
            scheduleSave()
            return
        }
        let insertIdx = movingForward ? targetIdx + 1 : targetIdx
        spaces[sIdx].folders.insert(folder, at: min(insertIdx, spaces[sIdx].folders.count))
        scheduleSave()
    }

    public func moveFolder(_ sourceFolderID: UUID, intoParent parentFolderID: UUID?) {
        guard sourceFolderID != parentFolderID else { return }
        let sIdx = activeSpaceIndex
        if let parentFolderID,
           isFolder(parentFolderID, descendantOf: sourceFolderID, in: spaces[sIdx].folders) {
            return
        }
        guard let srcIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == sourceFolderID }) else { return }
        spaces[sIdx].folders[srcIdx].parentFolderID = parentFolderID
        if let parentFolderID, let pIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == parentFolderID }) {
            spaces[sIdx].folders[pIdx].isExpanded = true
        }
        scheduleSave()
    }

    private func isFolder(_ candidateID: UUID, descendantOf ancestorID: UUID, in folders: [TabFolder]) -> Bool {
        var cursor: UUID? = candidateID
        var visited = Set<UUID>()
        while let current = cursor {
            if current == ancestorID { return true }
            if !visited.insert(current).inserted { break }
            cursor = folders.first(where: { $0.id == current })?.parentFolderID
        }
        return false
    }

    @discardableResult
    public func createFolder(
        name: String = "",
        parentFolderID: UUID? = nil,
        iconName: String = "folder",
        color: FolderAccentColor? = nil
    ) -> TabFolder {
        let sIdx = activeSpaceIndex
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String = {
            if !trimmed.isEmpty { return trimmed }
            let existing = Set(spaces[sIdx].folders.map(\.name))
            return TabFolder.nextDefaultAnimalName(excluding: existing)
        }()
        let folderID = UUID()
        let usedColors = Set(spaces[sIdx].folders.map(\.resolvedColor))
        let resolvedColor = color ?? FolderAccentColor.nextDefaultColor(excluding: usedColors, fallbackID: folderID)
        let folder = TabFolder(
            id: folderID,
            name: resolvedName,
            iconName: iconName,
            isExpanded: true,
            parentFolderID: parentFolderID,
            color: resolvedColor
        )
        spaces[sIdx].folders.append(folder)
        if let parentFolderID, let pIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == parentFolderID }) {
            spaces[sIdx].folders[pIdx].isExpanded = true
        }
        scheduleSave()
        return folder
    }

    public func setFolderColor(id: UUID, color: FolderAccentColor) {
        let sIdx = activeSpaceIndex
        if let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == id }) {
            guard spaces[sIdx].folders[fIdx].color != color else { return }
            spaces[sIdx].folders[fIdx].color = color
            scheduleSave()
        }
    }

    public func renameFolder(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sIdx = activeSpaceIndex
        if let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == id }) {
            spaces[sIdx].folders[fIdx].name = trimmed
            scheduleSave()
        }
    }

    public func toggleFolderExpanded(id: UUID) {
        let sIdx = activeSpaceIndex
        if let fIdx = spaces[sIdx].folders.firstIndex(where: { $0.id == id }) {
            spaces[sIdx].folders[fIdx].isExpanded.toggle()
            scheduleSave()
        }
    }

    public func deleteFolder(id: UUID) {
        let sIdx = activeSpaceIndex
        let parentID = spaces[sIdx].folders.first(where: { $0.id == id })?.parentFolderID
        for tIdx in spaces[sIdx].tabs.indices where spaces[sIdx].tabs[tIdx].folderID == id {
            spaces[sIdx].tabs[tIdx].folderID = parentID
        }
        for fIdx in spaces[sIdx].folders.indices where spaces[sIdx].folders[fIdx].parentFolderID == id {
            spaces[sIdx].folders[fIdx].parentFolderID = parentID
        }
        spaces[sIdx].folders.removeAll { $0.id == id }
        scheduleSave()
    }

    public func presentNewFolderSheet(parentFolderID: UUID? = nil) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            let folder = createFolder(name: "", parentFolderID: parentFolderID)
            inlineRenamingTabID = nil
            inlineFolderPlaceholderName = folder.name
            inlineRenamingFolderID = folder.id
        }
    }

    public func presentRenameFolderSheet(folderID: UUID) {
        inlineRenamingTabID = nil
        inlineFolderPlaceholderName = nil
        inlineRenamingFolderID = folderID
    }

    public func commitInlineFolderRename(folderID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            renameFolder(id: folderID, name: trimmed)
        } else if let placeholder = inlineFolderPlaceholderName, !placeholder.isEmpty {
            renameFolder(id: folderID, name: placeholder)
        }
        if inlineRenamingFolderID == folderID {
            inlineRenamingFolderID = nil
            inlineFolderPlaceholderName = nil
        }
    }

    public func cancelInlineFolderRename(folderID: UUID) {
        if inlineRenamingFolderID == folderID {
            inlineRenamingFolderID = nil
            inlineFolderPlaceholderName = nil
        }
    }
}
