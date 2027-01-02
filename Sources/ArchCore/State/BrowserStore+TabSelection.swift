import AppKit
import Foundation
import SwiftUI

// MARK: - 複数選択と名前の変更

extension BrowserStore {
    public func clearTabSelection() {
        if !selectedTabIDs.isEmpty {
            selectedTabIDs.removeAll()
        }
    }

    public func presentRenameTab(tabID: UUID) {
        guard tab(withID: tabID) != nil else { return }
        inlineRenamingFolderID = nil
        inlineRenamingTabID = tabID
    }

    public func renameTab(id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated = mutateTab(id) { tab, _ -> Bool in
            guard tab.customTitle != trimmed else { return false }
            tab.customTitle = trimmed
            return true
        } ?? false
        if updated {
            pulses.trigger(id)
            scheduleSave()
        }
    }

    public func clearCustomTabTitle(id: UUID) {
        let updated = mutateTab(id) { tab, _ -> Bool in
            guard tab.customTitle != nil else { return false }
            tab.customTitle = nil
            return true
        } ?? false
        if updated {
            pulses.trigger(id)
            scheduleSave()
        }
    }

    public func commitInlineTabRename(tabID: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            renameTab(id: tabID, title: trimmed)
        }
        if inlineRenamingTabID == tabID {
            inlineRenamingTabID = nil
        }
    }

    public func cancelInlineTabRename(tabID: UUID) {
        if inlineRenamingTabID == tabID {
            inlineRenamingTabID = nil
        }
    }

    public func isTabMultiSelected(_ tabID: UUID) -> Bool {
        selectedTabIDs.count > 1 && selectedTabIDs.contains(tabID)
    }

    /// Handles a sidebar tab or tile click with macOS selection modifiers:
    /// - Shift: contiguous range selection from `selectionAnchorTabID` (or `activeTab`)
    /// - Command: toggle membership in `selectedTabIDs`
    /// - Plain click: clear multi-selection and open the clicked tab immediately
    public func handleTabClick(_ tabID: UUID, modifiers: NSEvent.ModifierFlags = [], inSpaceID: UUID? = nil) {
        if isCommandBarPresented {
            isCommandBarPresented = false
        }
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) {
            selectTabRange(to: tabID)
            return
        }
        if flags.contains(.command) {
            toggleTabSelection(tabID)
            return
        }
        clearTabSelection()
        selectionAnchorTabID = tabID
        let targetSpaceID = inSpaceID ?? activeSpaceID
        if targetSpaceID == activeSpaceID,
           activeTab?.id == tabID,
           let tab = tab(withID: tabID),
           tab.isFavorite,
           tab.canResetToPinnedURL {
            resetTabToPinnedURL(tabID: tabID)
            return
        }
        selectTab(tabID, inSpaceID: inSpaceID)
    }

    public func selectTabRange(to targetTabID: UUID) {
        let ordered = orderedVisibleTabs(in: activeSpace)
        let orderedIDs = ordered.map(\.id)
        guard let targetIdx = orderedIDs.firstIndex(of: targetTabID) else { return }

        let anchorID: UUID = {
            if let anchor = selectionAnchorTabID, orderedIDs.contains(anchor) {
                return anchor
            }
            if let active = activeTab?.id, orderedIDs.contains(active) {
                return active
            }
            return targetTabID
        }()
        guard let anchorIdx = orderedIDs.firstIndex(of: anchorID) else { return }

        let low = min(anchorIdx, targetIdx)
        let high = max(anchorIdx, targetIdx)
        selectedTabIDs = Set(orderedIDs[low...high])
        selectionAnchorTabID = anchorID
    }

    public func toggleTabSelection(_ tabID: UUID) {
        guard tab(withID: tabID) != nil else { return }
        if selectedTabIDs.isEmpty, let currentActive = activeTab?.id, currentActive != tabID {
            selectedTabIDs.insert(currentActive)
        }
        if selectedTabIDs.contains(tabID) {
            selectedTabIDs.remove(tabID)
        } else {
            selectedTabIDs.insert(tabID)
        }
        selectionAnchorTabID = tabID
    }

    /// Returns the tab IDs targeted by dragging or context-menu actions on `clickedTabID`,
    /// ordered to match the sidebar's visible order.
    public func effectiveActionTabIDs(for clickedTabID: UUID) -> [UUID] {
        guard selectedTabIDs.count > 1, selectedTabIDs.contains(clickedTabID) else {
            return [clickedTabID]
        }
        return orderedTabIDs(from: selectedTabIDs)
    }

    internal func orderedTabIDs(from idSet: Set<UUID>) -> [UUID] {
        guard !idSet.isEmpty else { return [] }
        var result: [UUID] = []
        var seen: Set<UUID> = []

        for tab in orderedVisibleTabs(in: activeSpace) where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        // Preserve any selected IDs that are currently hidden inside collapsed folders.
        for tab in sharedFavorites where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        for tab in activeSpace.tabs where idSet.contains(tab.id) {
            if seen.insert(tab.id).inserted {
                result.append(tab.id)
            }
        }
        return result
    }

    internal func pruneSelectedTabIDs() {
        if let renaming = inlineRenamingTabID, tab(withID: renaming) == nil {
            inlineRenamingTabID = nil
        }
        guard !selectedTabIDs.isEmpty else { return }
        var valid = Set(sharedFavorites.map(\.id))
        valid.formUnion(activeSpace.tabs.map(\.id))
        selectedTabIDs.formIntersection(valid)
        if let anchor = selectionAnchorTabID, !valid.contains(anchor) {
            selectionAnchorTabID = activeTab?.id
        }
    }
}
