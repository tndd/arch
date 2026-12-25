import AppKit
import SwiftUI
import UniformTypeIdentifiers

internal enum SidebarDragPayload {
    static let tabsPrefix = "arch-tabs:"
    static let folderPrefix = "arch-folder:"

    static func encodeTabs(_ ids: [UUID]) -> String {
        tabsPrefix + ids.map(\.uuidString).joined(separator: ",")
    }

    static func encodeFolder(_ id: UUID) -> String {
        folderPrefix + id.uuidString
    }

    static func decodeTabs(from string: String) -> [UUID]? {
        guard string.hasPrefix(tabsPrefix) else { return nil }
        let body = string.dropFirst(tabsPrefix.count)
        let ids = body.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        return ids.isEmpty ? nil : ids
    }

    static func decodeFolder(from string: String) -> UUID? {
        guard string.hasPrefix(folderPrefix) else { return nil }
        return UUID(uuidString: String(string.dropFirst(folderPrefix.count)))
    }
}

@MainActor
@Observable
internal final class SidebarDragSession {
    var draggingTabIDs: [UUID] = []
    var draggingFolderID: UUID?
    var hoverTargetTabID: UUID?
    var hoverTargetFolderID: UUID?
    var isHoveringFavorites: Bool = false
    var isHoveringPinned: Bool = false
    var isHoveringToday: Bool = false

    var draggingTabID: UUID? {
        draggingTabIDs.first
    }

    var isDragging: Bool {
        !draggingTabIDs.isEmpty || draggingFolderID != nil
    }

    func isDraggingTab(_ id: UUID) -> Bool {
        draggingTabIDs.contains(id)
    }

    func beginDraggingTabs(_ ids: [UUID]) {
        draggingTabIDs = ids
        draggingFolderID = nil
        clearHoverTargets()
    }

    func beginDraggingFolder(_ id: UUID) {
        draggingFolderID = id
        draggingTabIDs = []
        clearHoverTargets()
    }

    func clearHoverTargets() {
        hoverTargetTabID = nil
        hoverTargetFolderID = nil
        isHoveringFavorites = false
        isHoveringPinned = false
        isHoveringToday = false
    }

    func endDrag(animated: Bool = true) {
        let reset = {
            self.draggingTabIDs = []
            self.draggingFolderID = nil
            self.clearHoverTargets()
        }
        if animated {
            withAnimation(.easeOut(duration: 0.14), reset)
        } else {
            reset()
        }
    }
}

// MARK: - AppKit Click + Shift/Cmd-Click + Drag Source Overlay (#69, #72, #73)

/// Dedicated AppKit `NSView` handling single click, Shift/Cmd multi-select, and drag initiation
/// without SwiftUI `Button` + `.onDrag` + `.onTapGesture` gesture arbitration.
/// - Single click fires unconditionally on `mouseUp` (even on unfocused windows via `acceptsFirstMouse`).
/// - Drags start only after moving >= 4pt and use real `NSDraggingSession`, so `endedAt` always fires.
/// - Right-clicks pass straight through to SwiftUI `.contextMenu`.
internal struct SidebarItemInteractionOverlay: NSViewRepresentable {
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onPrepareDrag: @MainActor () -> SidebarDragDescriptor?
    let onDragEnded: @MainActor () -> Void

    struct SidebarDragDescriptor {
        let payload: String
        let title: String
        let count: Int
        let isDarkBackground: Bool
    }

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onPrepareDrag = onPrepareDrag
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onPrepareDrag = onPrepareDrag
        nsView.onDragEnded = onDragEnded
    }
}

internal final class SidebarItemInteractionNSView: NSView, NSDraggingSource {
    var onClick: (@MainActor (NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    var onPrepareDrag: (@MainActor () -> SidebarItemInteractionOverlay.SidebarDragDescriptor?)?
    var onDragEnded: (@MainActor () -> Void)?

    private var mouseDownPoint: NSPoint?
    private var mouseDownModifiers: NSEvent.ModifierFlags = []
    private var didStartDrag: Bool = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            mouseDownPoint = nil
            didStartDrag = false
            super.rightMouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        mouseDownModifiers = event.modifierFlags
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4.0 else { return }

        guard let descriptor = onPrepareDrag?() else { return }
        didStartDrag = true

        let pbItem = NSPasteboardItem()
        pbItem.setString(descriptor.payload, forType: .string)

        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let preview = Self.makeDragPreviewImage(
            title: descriptor.title,
            count: descriptor.count,
            isDark: descriptor.isDarkBackground
        )
        let frame = NSRect(
            x: current.x - preview.size.width * 0.25,
            y: current.y - preview.size.height * 0.5,
            width: preview.size.width,
            height: preview.size.height
        )
        dragItem.setDraggingFrame(frame, contents: preview)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = didStartDrag
        let hadDown = (mouseDownPoint != nil)
        let modifiers = mouseDownModifiers.union(event.modifierFlags)
        mouseDownPoint = nil
        didStartDrag = false

        if hadDown && !wasDrag {
            let flags = modifiers.intersection(.deviceIndependentFlagsMask)
            if event.clickCount == 2,
               !flags.contains(.shift),
               !flags.contains(.command),
               let onDoubleClick {
                onDoubleClick()
            } else {
                onClick?(modifiers)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
        super.rightMouseDown(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        didStartDrag = false
        mouseDownPoint = nil
        onDragEnded?()
    }

    private static func makeDragPreviewImage(title: String, count: Int, isDark: Bool) -> NSImage {
        let displayTitle: String = {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return count > 1 ? "\(count) tabs" : "Tab" }
            if trimmed.count > 26 { return String(trimmed.prefix(25)) + "…" }
            return trimmed
        }()

        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let textColor = isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.9)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textSize = (displayTitle as NSString).size(withAttributes: attrs)

        let badgeExtra: CGFloat = count > 1 ? 28 : 0
        let width = min(230, max(96, textSize.width + 28 + badgeExtra))
        let height: CGFloat = 30
        let size = NSSize(width: width, height: height)

        let image = NSImage(size: size)
        image.lockFocus()

        let pillRect = NSRect(x: 1, y: 1, width: width - 2, height: height - 2)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        let bg = isDark
            ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 0.94)
            : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 0.96)
        bg.setFill()
        path.fill()

        let border = isDark ? NSColor.white.withAlphaComponent(0.24) : NSColor.black.withAlphaComponent(0.18)
        border.setStroke()
        path.lineWidth = 1
        path.stroke()

        let textRect = NSRect(
            x: 12,
            y: (height - textSize.height) / 2,
            width: width - 24 - badgeExtra,
            height: textSize.height
        )
        (displayTitle as NSString).draw(in: textRect, withAttributes: attrs)

        if count > 1 {
            let badgeText = "\(count)"
            let badgeFont = NSFont.systemFont(ofSize: 11, weight: .bold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: NSColor.white]
            let bSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
            let badgeW = max(20, bSize.width + 10)
            let badgeRect = NSRect(x: width - badgeW - 6, y: (height - 19) / 2, width: badgeW, height: 19)
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 9.5, yRadius: 9.5)
            NSColor.controlAccentColor.setFill()
            badgePath.fill()
            (badgeText as NSString).draw(
                at: NSPoint(x: badgeRect.midX - bSize.width / 2, y: badgeRect.midY - bSize.height / 2),
                withAttributes: badgeAttrs
            )
        }

        image.unlockFocus()
        return image
    }
}

// MARK: - Commit-on-Drop Delegates (Never Destroy Drag Source Mid-Drag, #69, #73)

internal struct TabDropDelegate: DropDelegate {
    let targetTabID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        guard !dragSession.draggingTabIDs.isEmpty,
              !dragSession.isDraggingTab(targetTabID) else {
            return
        }
        dragSession.hoverTargetTabID = targetTabID
        dragSession.hoverTargetFolderID = nil
    }

    func dropExited(info: DropInfo) {
        if dragSession.hoverTargetTabID == targetTabID {
            dragSession.hoverTargetTabID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let draggedIDs = dragSession.draggingTabIDs
        dragSession.endDrag()
        guard !draggedIDs.isEmpty else { return false }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            store.reorderOrMoveTabs(draggedIDs, onto: targetTabID)
        }
        return true
    }
}

internal struct FavoritesAreaDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        guard !dragSession.draggingTabIDs.isEmpty else { return }
        isTargeted = true
        dragSession.isHoveringFavorites = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        dragSession.isHoveringFavorites = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !dragSession.draggingTabIDs.isEmpty else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let draggedIDs = dragSession.draggingTabIDs
        dragSession.endDrag()
        guard !draggedIDs.isEmpty else { return false }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            store.moveTabsToFavorites(draggedIDs, before: nil)
        }
        return true
    }
}

internal struct PinnedSectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        guard dragSession.isDragging else { return }
        isTargeted = true
        dragSession.isHoveringPinned = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        dragSession.isHoveringPinned = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let draggedTabIDs = dragSession.draggingTabIDs
        let draggedFolderID = dragSession.draggingFolderID
        dragSession.endDrag()

        if !draggedTabIDs.isEmpty {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveTabsToPinned(draggedTabIDs, folderID: nil, before: nil)
            }
            return true
        }
        if let draggedFolderID {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveFolder(draggedFolderID, intoParent: nil)
            }
            return true
        }
        return false
    }
}

internal struct TodaySectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        guard !dragSession.draggingTabIDs.isEmpty else { return }
        isTargeted = true
        dragSession.isHoveringToday = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        dragSession.isHoveringToday = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let draggedTabIDs = dragSession.draggingTabIDs
        dragSession.endDrag()
        guard !draggedTabIDs.isEmpty else { return false }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            store.moveTabsToToday(draggedTabIDs, before: nil)
        }
        return true
    }
}

internal struct FolderDropDelegate: DropDelegate {
    let targetFolderID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        guard dragSession.isDragging else { return }
        isTargeted = true
        dragSession.hoverTargetFolderID = targetFolderID
        dragSession.hoverTargetTabID = nil
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        if dragSession.hoverTargetFolderID == targetFolderID {
            dragSession.hoverTargetFolderID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let draggedTabIDs = dragSession.draggingTabIDs
        let draggedFolderID = dragSession.draggingFolderID
        dragSession.endDrag()

        if let draggedFolderID, draggedFolderID != targetFolderID {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderFolder(draggedFolderID, onto: targetFolderID)
            }
            return true
        }
        if !draggedTabIDs.isEmpty {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.moveTabsToPinned(draggedTabIDs, folderID: targetFolderID, before: nil)
            }
            return true
        }
        return false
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
