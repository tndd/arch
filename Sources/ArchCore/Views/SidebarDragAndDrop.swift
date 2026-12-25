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

/// Persistent sidebar-level drag host & virtual live-preview state machine.
/// Keeps `BrowserStore` arrays completely untouched during drag so SwiftUI never destroys
/// an active drag source mid-flight (#69), while projecting live spring positions — including
/// morphing a dragged tab into a live Grid tile the instant it hovers over the Grid!
@MainActor
@Observable
internal final class SidebarDragSession {
    var draggingTabIDs: [UUID] = []
    var draggingFolderID: UUID?
    var previewTarget: BrowserStore.SidebarTabDropTarget?
    var hoverTargetFolderID: UUID?
    var lastPreviewUpdateTime: Date = .distantPast

    @ObservationIgnored
    weak var dragHostView: SidebarDragHostNSView?

    var draggingTabID: UUID? {
        draggingTabIDs.first
    }

    var isDragging: Bool {
        !draggingTabIDs.isEmpty || draggingFolderID != nil
    }

    var isDraggingTabs: Bool {
        !draggingTabIDs.isEmpty
    }

    func isDraggingTab(_ id: UUID) -> Bool {
        draggingTabIDs.contains(id)
    }

    func beginDraggingTabs(_ ids: [UUID], store: BrowserStore) {
        draggingTabIDs = ids
        draggingFolderID = nil
        hoverTargetFolderID = nil
        lastPreviewUpdateTime = .distantPast
        previewTarget = ids.first.flatMap { initialTarget(for: $0, in: store) }
    }

    func beginDraggingFolder(_ id: UUID) {
        draggingFolderID = id
        draggingTabIDs = []
        previewTarget = nil
        hoverTargetFolderID = nil
        lastPreviewUpdateTime = .distantPast
    }

    func startSystemDrag(descriptor: SidebarItemInteractionOverlay.SidebarDragDescriptor, event: NSEvent) -> Bool {
        guard let host = dragHostView, host.window != nil else {
            return false
        }
        host.beginDrag(descriptor: descriptor, event: event) { [weak self] in
            self?.endDrag()
        }
        return true
    }

    func endDrag(animated: Bool = true) {
        guard isDragging || previewTarget != nil || hoverTargetFolderID != nil else { return }
        let reset = {
            self.draggingTabIDs = []
            self.draggingFolderID = nil
            self.previewTarget = nil
            self.hoverTargetFolderID = nil
        }
        if animated {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86), reset)
        } else {
            var tx = Transaction(animation: nil)
            tx.disablesAnimations = true
            withTransaction(tx, reset)
        }
    }

    // MARK: - Live Projected Lists (Zero Store Mutation Mid-Drag)

    func projectedFavorites(base: [BrowserTab], store: BrowserStore) -> [BrowserTab] {
        guard isDraggingTabs, let primaryID = draggingTabID, let primary = store.tab(withID: primaryID) else {
            return base
        }
        let dragSet = Set(draggingTabIDs)
        var filtered = base.filter { !dragSet.contains($0.id) }
        if case .favorites(let idx) = previewTarget {
            filtered.insert(primary, at: min(max(0, idx), filtered.count))
        }
        return filtered
    }

    func projectedPinnedTabs(base: [BrowserTab], folderID: UUID?, store: BrowserStore) -> [BrowserTab] {
        guard isDraggingTabs, let primaryID = draggingTabID, let primary = store.tab(withID: primaryID) else {
            return base
        }
        let dragSet = Set(draggingTabIDs)
        var filtered = base.filter { !dragSet.contains($0.id) }
        if case .pinned(let targetFolderID, let idx) = previewTarget, targetFolderID == folderID {
            filtered.insert(primary, at: min(max(0, idx), filtered.count))
        }
        return filtered
    }

    func projectedTodayTabs(base: [BrowserTab], store: BrowserStore) -> [BrowserTab] {
        guard isDraggingTabs, let primaryID = draggingTabID, let primary = store.tab(withID: primaryID) else {
            return base
        }
        let dragSet = Set(draggingTabIDs)
        var filtered = base.filter { !dragSet.contains($0.id) }
        if case .today(let idx) = previewTarget {
            filtered.insert(primary, at: min(max(0, idx), filtered.count))
        }
        return filtered
    }

    // MARK: - Live Spring Reorder Helpers

    private func canUpdatePreviewNow(minInterval: TimeInterval = 0.05) -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastPreviewUpdateTime) < minInterval {
            return false
        }
        lastPreviewUpdateTime = now
        return true
    }

    func updatePreviewOntoTab(_ targetTabID: UUID, section: DropSectionKind, store: BrowserStore) {
        guard isDraggingTabs,
              !isDraggingTab(targetTabID),
              canUpdatePreviewNow() else {
            return
        }

        let dragSet = Set(draggingTabIDs)
        let baseList: [BrowserTab]
        let projectedList: [BrowserTab]
        let makeTarget: (Int) -> BrowserStore.SidebarTabDropTarget
        let currentIndexInSameSection: Int?

        switch section {
        case .favorites:
            baseList = store.sharedFavorites.filter { !dragSet.contains($0.id) }
            projectedList = projectedFavorites(base: store.sharedFavorites, store: store)
            makeTarget = { .favorites(index: $0) }
            if case .favorites(let idx) = previewTarget { currentIndexInSameSection = idx } else { currentIndexInSameSection = nil }

        case .pinned(let folderID):
            let raw = (folderID == nil) ? store.activeSpace.topLevelPinnedTabs : store.activeSpace.tabs(inFolder: folderID!)
            baseList = raw.filter { !dragSet.contains($0.id) }
            projectedList = projectedPinnedTabs(base: raw, folderID: folderID, store: store)
            makeTarget = { .pinned(folderID: folderID, index: $0) }
            if case .pinned(let fid, let idx) = previewTarget, fid == folderID { currentIndexInSameSection = idx } else { currentIndexInSameSection = nil }

        case .today:
            baseList = store.activeSpace.todayTabs.filter { !dragSet.contains($0.id) }
            projectedList = projectedTodayTabs(base: store.activeSpace.todayTabs, store: store)
            makeTarget = { .today(index: $0) }
            if case .today(let idx) = previewTarget { currentIndexInSameSection = idx } else { currentIndexInSameSection = nil }
        }

        guard let baseIdx = baseList.firstIndex(where: { $0.id == targetTabID }) else { return }

        let nextIdx: Int
        if let cur = currentIndexInSameSection,
           let targetProjectedIdx = projectedList.firstIndex(where: { $0.id == targetTabID }) {
            nextIdx = (cur < targetProjectedIdx) ? (baseIdx + 1) : baseIdx
        } else {
            nextIdx = baseIdx
        }

        let nextTarget = makeTarget(min(max(0, nextIdx), baseList.count))
        guard nextTarget != previewTarget else { return }
        hoverTargetFolderID = nil
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            previewTarget = nextTarget
        }
    }

    func updatePreviewToSectionEnd(_ section: DropSectionKind, store: BrowserStore, preferTop: Bool = false) {
        guard isDraggingTabs else { return }
        let dragSet = Set(draggingTabIDs)
        let nextTarget: BrowserStore.SidebarTabDropTarget

        switch section {
        case .favorites:
            if case .favorites = previewTarget { return }
            let count = store.sharedFavorites.filter { !dragSet.contains($0.id) }.count
            nextTarget = .favorites(index: preferTop ? 0 : count)
        case .pinned(let folderID):
            if !preferTop, case .pinned(let fid, _) = previewTarget, fid == folderID { return }
            let raw = (folderID == nil) ? store.activeSpace.topLevelPinnedTabs : store.activeSpace.tabs(inFolder: folderID!)
            let count = raw.filter { !dragSet.contains($0.id) }.count
            nextTarget = .pinned(folderID: folderID, index: preferTop ? 0 : count)
        case .today:
            if case .today = previewTarget { return }
            let count = store.activeSpace.todayTabs.filter { !dragSet.contains($0.id) }.count
            nextTarget = .today(index: preferTop ? 0 : count)
        }

        guard nextTarget != previewTarget, canUpdatePreviewNow(minInterval: 0.04) else { return }
        hoverTargetFolderID = nil
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            previewTarget = nextTarget
        }
    }

    func commitTabDrop(into store: BrowserStore, fallback: BrowserStore.SidebarTabDropTarget? = nil) -> Bool {
        let ids = draggingTabIDs
        let target = previewTarget ?? fallback
        endDrag(animated: false)
        guard !ids.isEmpty, let target else { return false }
        store.placeTabs(ids, at: target)
        return true
    }

    private func initialTarget(for tabID: UUID, in store: BrowserStore) -> BrowserStore.SidebarTabDropTarget? {
        if let fIdx = store.sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            return .favorites(index: fIdx)
        }
        if let tab = store.activeSpace.tabs.first(where: { $0.id == tabID }) {
            if tab.isPinned {
                let raw = (tab.folderID == nil)
                    ? store.activeSpace.topLevelPinnedTabs
                    : store.activeSpace.tabs(inFolder: tab.folderID!)
                let idx = raw.firstIndex(where: { $0.id == tabID }) ?? raw.count
                return .pinned(folderID: tab.folderID, index: idx)
            } else {
                let idx = store.activeSpace.todayTabs.firstIndex(where: { $0.id == tabID }) ?? store.activeSpace.todayTabs.count
                return .today(index: idx)
            }
        }
        return nil
    }
}

internal enum DropSectionKind {
    case favorites
    case pinned(folderID: UUID?)
    case today
}

// MARK: - Persistent Sidebar-Level NSDraggingSource Host

internal struct SidebarDragHostRepresentable: NSViewRepresentable {
    let dragSession: SidebarDragSession

    func makeNSView(context: Context) -> SidebarDragHostNSView {
        let view = SidebarDragHostNSView()
        dragSession.dragHostView = view
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostNSView, context: Context) {
        dragSession.dragHostView = nsView
    }
}

internal final class SidebarDragHostNSView: NSView, NSDraggingSource {
    private var onEnded: (@MainActor () -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func beginDrag(
        descriptor: SidebarItemInteractionOverlay.SidebarDragDescriptor,
        event: NSEvent,
        onEnded: @escaping @MainActor () -> Void
    ) {
        self.onEnded = onEnded

        let pbItem = NSPasteboardItem()
        pbItem.setString(descriptor.payload, forType: .string)

        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let preview = descriptor.dragImage ?? SidebarItemInteractionNSView.makeFallbackTabPreviewImage(
            title: descriptor.title,
            count: descriptor.count,
            isDark: descriptor.isDarkBackground,
            isTile: descriptor.isTile,
            size: descriptor.dragFrameInHost?.size ?? NSSize(width: 200, height: 32)
        )
        let frame: NSRect
        if let exactFrame = descriptor.dragFrameInHost {
            frame = exactFrame
        } else {
            let localPoint = convert(event.locationInWindow, from: nil)
            frame = NSRect(
                x: localPoint.x - preview.size.width * 0.25,
                y: localPoint.y - preview.size.height * 0.5,
                width: preview.size.width,
                height: preview.size.height
            )
        }
        dragItem.setDraggingFrame(frame, contents: preview)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let callback = onEnded
        onEnded = nil
        callback?()
    }
}

// MARK: - AppKit Click + Double-Click + Shift/Cmd-Click + Drag Trigger Overlay (#69, #72, #73, #74)

internal struct SidebarItemInteractionOverlay: NSViewRepresentable {
    let dragSession: SidebarDragSession
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onPrepareDrag: @MainActor () -> SidebarDragDescriptor?
    let onDragEnded: @MainActor () -> Void

    struct SidebarDragDescriptor {
        let payload: String
        let title: String
        let count: Int
        let isDarkBackground: Bool
        var isTile: Bool = false
        var iconHost: String? = nil
        var iconURL: URL? = nil
        var dragImage: NSImage? = nil
        var dragFrameInHost: NSRect? = nil
    }

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.dragSession = dragSession
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onPrepareDrag = onPrepareDrag
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.dragSession = dragSession
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onPrepareDrag = onPrepareDrag
        nsView.onDragEnded = onDragEnded
    }
}

internal final class SidebarItemInteractionNSView: NSView, NSDraggingSource {
    weak var dragSession: SidebarDragSession?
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

        guard var descriptor = onPrepareDrag?() else { return }
        didStartDrag = true

        // Snapshot the REAL tab row / tile pixels right where the user grabbed it so the user
        // physically lifts and moves the actual tab/tile itself instead of a generic pill.
        let captureRectInWindow = Self.computeCaptureRectInWindow(
            from: self,
            isTile: descriptor.isTile
        )
        if let captureRectInWindow, let hostView = dragSession?.dragHostView, let window = self.window {
            let hostFrame = hostView.convert(captureRectInWindow, from: nil)
            if let snapshot = Self.captureSnapshot(
                in: window,
                windowRect: captureRectInWindow,
                cornerRadius: descriptor.isTile ? 10 : 8,
                isDark: descriptor.isDarkBackground,
                count: descriptor.count
            ) {
                descriptor.dragImage = snapshot
                descriptor.dragFrameInHost = hostFrame.insetBy(dx: -10, dy: -10)
            } else {
                descriptor.dragFrameInHost = hostFrame
            }
        }

        // Launch drag on the persistent sidebar-level NSView so moving/morphing this row
        // across sections (e.g. Stock -> Grid tile) never invalidates the active NSDraggingSource.
        if dragSession?.startSystemDrag(descriptor: descriptor, event: event) == true {
            return
        }

        // Fallback if host isn't mounted yet.
        let pbItem = NSPasteboardItem()
        pbItem.setString(descriptor.payload, forType: .string)
        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let preview = descriptor.dragImage ?? Self.makeFallbackTabPreviewImage(
            title: descriptor.title,
            count: descriptor.count,
            isDark: descriptor.isDarkBackground,
            isTile: descriptor.isTile,
            size: NSSize(width: max(120, bounds.width), height: max(28, bounds.height))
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

    private static func computeCaptureRectInWindow(from view: NSView, isTile: Bool) -> NSRect? {
        guard view.window != nil else { return nil }
        let labelRect = view.convert(view.bounds, to: nil)
        guard labelRect.width >= 16, labelRect.height >= 16 else { return nil }
        if isTile {
            return labelRect
        }
        // Expand horizontally/vertically slightly to capture the full padded row background & trailing edge.
        let expanded = NSRect(
            x: max(0, labelRect.minX - 8),
            y: max(0, labelRect.minY - 6),
            width: labelRect.width + 16,
            height: labelRect.height + 12
        )
        return expanded
    }

    /// Captures the actual rendered tab row or tile from the window's contentView,
    /// clips it to matching rounded corners, and adds a subtle lift shadow (plus a refined
    /// count badge when dragging multiple tabs).
    private static func captureSnapshot(
        in window: NSWindow,
        windowRect: NSRect,
        cornerRadius: CGFloat,
        isDark: Bool,
        count: Int
    ) -> NSImage? {
        guard let contentView = window.contentView else { return nil }
        let viewRect = contentView.convert(windowRect, from: nil).intersection(contentView.bounds)
        guard viewRect.width >= 16, viewRect.height >= 16 else { return nil }

        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: viewRect) else {
            return nil
        }
        rep.size = viewRect.size
        contentView.cacheDisplay(in: viewRect, to: rep)

        let raw = NSImage(size: viewRect.size)
        raw.addRepresentation(rep)

        let shadowPad: CGFloat = 10
        let outSize = NSSize(
            width: viewRect.width + shadowPad * 2,
            height: viewRect.height + shadowPad * 2
        )
        let lifted = NSImage(size: outSize)
        lifted.lockFocus()

        let cardRect = NSRect(x: shadowPad, y: shadowPad, width: viewRect.width, height: viewRect.height)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.48 : 0.28)
        shadow.shadowBlurRadius = 8
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()

        let backing = isDark
            ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 0.92)
            : NSColor(srgbRed: 0.97, green: 0.97, blue: 0.99, alpha: 0.94)
        backing.setFill()
        cardPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        cardPath.addClip()
        raw.draw(in: cardRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let subtleEdge = isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.12)
        subtleEdge.setStroke()
        cardPath.lineWidth = 0.75
        cardPath.stroke()

        if count > 1 {
            let badgeText = "\(count)"
            let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: badgeFont,
                .foregroundColor: isDark ? NSColor.black.withAlphaComponent(0.88) : NSColor.white
            ]
            let bSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
            let badgeW = max(19, bSize.width + 9)
            let badgeRect = NSRect(x: cardRect.maxX - badgeW - 5, y: cardRect.midY - 9.5, width: badgeW, height: 19)
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 9.5, yRadius: 9.5)
            let badgeFill = isDark ? NSColor.white.withAlphaComponent(0.90) : NSColor.black.withAlphaComponent(0.80)
            badgeFill.setFill()
            badgePath.fill()
            (badgeText as NSString).draw(
                at: NSPoint(x: badgeRect.midX - bSize.width / 2, y: badgeRect.midY - bSize.height / 2),
                withAttributes: badgeAttrs
            )
        }

        lifted.unlockFocus()
        return lifted
    }

    static func makeFallbackTabPreviewImage(
        title: String,
        count: Int,
        isDark: Bool,
        isTile: Bool,
        size: NSSize
    ) -> NSImage {
        let width = max(isTile ? 56 : 140, min(240, size.width))
        let height = max(isTile ? 42 : 30, min(64, size.height))
        let imgSize = NSSize(width: width, height: height)
        let image = NSImage(size: imgSize)
        image.lockFocus()

        let rect = NSRect(x: 1, y: 1, width: width - 2, height: height - 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: isTile ? 10 : 8, yRadius: isTile ? 10 : 8)
        let bg = isDark
            ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 0.94)
            : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 0.96)
        bg.setFill()
        path.fill()

        if !isTile {
            let displayTitle = title.count > 24 ? String(title.prefix(23)) + "…" : title
            let font = NSFont.systemFont(ofSize: 13, weight: .medium)
            let textColor = isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.9)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let textSize = (displayTitle as NSString).size(withAttributes: attrs)
            (displayTitle as NSString).draw(
                at: NSPoint(x: 12, y: (height - textSize.height) / 2),
                withAttributes: attrs
            )
        }

        if count > 1 {
            let badgeText = "\(count)"
            let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: NSColor.white]
            let bSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
            let badgeW = max(18, bSize.width + 8)
            let badgeRect = NSRect(x: width - badgeW - 5, y: (height - 18) / 2, width: badgeW, height: 18)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 9, yRadius: 9).fill()
            (badgeText as NSString).draw(
                at: NSPoint(x: badgeRect.midX - bSize.width / 2, y: badgeRect.midY - bSize.height / 2),
                withAttributes: badgeAttrs
            )
        }

        image.unlockFocus()
        return image
    }
}

// MARK: - Live Spring Preview Drop Delegates (Zero Store Mutation Mid-Drag, Zero Blue Borders)

internal struct TabDropDelegate: DropDelegate {
    let targetTabID: UUID
    let section: DropSectionKind
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        dragSession.updatePreviewOntoTab(targetTabID, section: section, store: store)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragSession.commitTabDrop(into: store)
    }
}

internal struct FavoritesAreaDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        dragSession.updatePreviewToSectionEnd(.favorites, store: store)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dragSession.isDraggingTabs ? DropProposal(operation: .move) : DropProposal(operation: .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        let dragSet = Set(dragSession.draggingTabIDs)
        let fallbackCount = store.sharedFavorites.filter { !dragSet.contains($0.id) }.count
        return dragSession.commitTabDrop(into: store, fallback: .favorites(index: fallbackCount))
    }
}

internal struct PinnedSectionDropDelegate: DropDelegate {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    var preferTop: Bool = false

    func dropEntered(info: DropInfo) {
        if dragSession.isDraggingTabs {
            dragSession.updatePreviewToSectionEnd(.pinned(folderID: nil), store: store, preferTop: preferTop)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if dragSession.isDraggingTabs {
            let dragSet = Set(dragSession.draggingTabIDs)
            let count = store.activeSpace.topLevelPinnedTabs.filter { !dragSet.contains($0.id) }.count
            return dragSession.commitTabDrop(
                into: store,
                fallback: .pinned(folderID: nil, index: preferTop ? 0 : count)
            )
        }
        if let draggedFolderID = dragSession.draggingFolderID {
            dragSession.endDrag(animated: false)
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

    func dropEntered(info: DropInfo) {
        dragSession.updatePreviewToSectionEnd(.today, store: store)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let dragSet = Set(dragSession.draggingTabIDs)
        let fallbackCount = store.activeSpace.todayTabs.filter { !dragSet.contains($0.id) }.count
        return dragSession.commitTabDrop(into: store, fallback: .today(index: fallbackCount))
    }
}

internal struct FolderDropDelegate: DropDelegate {
    let targetFolderID: UUID
    let store: BrowserStore
    let dragSession: SidebarDragSession

    func dropEntered(info: DropInfo) {
        guard dragSession.isDragging else { return }
        if dragSession.isDraggingTabs {
            dragSession.updatePreviewToSectionEnd(.pinned(folderID: targetFolderID), store: store)
        }
        dragSession.hoverTargetFolderID = targetFolderID
    }

    func dropExited(info: DropInfo) {
        if dragSession.hoverTargetFolderID == targetFolderID {
            dragSession.hoverTargetFolderID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if let draggedFolderID = dragSession.draggingFolderID, draggedFolderID != targetFolderID {
            dragSession.endDrag(animated: false)
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                store.reorderFolder(draggedFolderID, onto: targetFolderID)
            }
            return true
        }
        if dragSession.isDraggingTabs {
            let dragSet = Set(dragSession.draggingTabIDs)
            let fallbackCount = store.activeSpace.tabs(inFolder: targetFolderID).filter { !dragSet.contains($0.id) }.count
            return dragSession.commitTabDrop(
                into: store,
                fallback: .pinned(folderID: targetFolderID, index: fallbackCount)
            )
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
