import AppKit
import SwiftUI

internal enum SidebarDragSpace {
    static let name = "archSidebarDragSpace"
}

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

internal struct DraggedTabVisual: Equatable {
    let tabID: UUID
    let title: String
    let host: String?
    let iconURL: URL?
    let count: Int
    let isDarkBackground: Bool
    let startedAsTile: Bool
    /// Pre-resolved once at drag start so 60-120Hz pointer moves never re-query FaviconCache.
    let cachedTileAccent: Color?

    @MainActor
    init(
        tabID: UUID,
        title: String,
        host: String?,
        iconURL: URL?,
        count: Int,
        isDarkBackground: Bool,
        startedAsTile: Bool,
        cachedTileAccent: Color? = nil
    ) {
        self.tabID = tabID
        self.title = title
        self.host = host
        self.iconURL = iconURL
        self.count = count
        self.isDarkBackground = isDarkBackground
        self.startedAsTile = startedAsTile
        if let cachedTileAccent {
            self.cachedTileAccent = cachedTileAccent
        } else if let host, !host.isEmpty {
            self.cachedTileAccent = FaviconCache.shared.accentColor(
                forHost: host,
                iconURL: iconURL,
                isDarkBackground: isDarkBackground
            )
        } else {
            self.cachedTileAccent = nil
        }
    }
}

internal struct DraggedFolderVisual: Equatable {
    let folderID: UUID
    let name: String
    let isExpanded: Bool
    let isDarkBackground: Bool
}

/// Pointer-driven live drag-and-drop engine for the sidebar.
/// Keeps `BrowserStore` untouched until drop so SwiftUI never tears down state mid-drag,
/// computes deterministic slot indices from live section geometry (zero ping-pong jitter),
/// and drives smooth spring displacement across Grid, Stock, Folders, and Flow as well as
/// live tab <-> tile morphing on the floating drag preview.
@MainActor
@Observable
internal final class SidebarDragSession {
    var draggingTabIDs: [UUID] = []
    var draggingFolderID: UUID?
    var previewTarget: BrowserStore.SidebarTabDropTarget?
    var hoverTargetFolderID: UUID?
    var folderDropTargetParentNil: Bool = false

    /// Current pointer position in `SidebarDragSpace` (top-left origin).
    var dragLocation: CGPoint = .zero
    /// Offset from cursor to the grabbed item's center when drag started.
    var dragGrabOffset: CGPoint = .zero
    /// Visual descriptor for the floating dragged tab(s).
    var draggedTabVisual: DraggedTabVisual?
    /// Visual descriptor for the floating dragged folder.
    var draggedFolderVisual: DraggedFolderVisual?

    // MARK: - Live Sidebar Geometry (Non-Observed to Avoid Extra Layout Passes)

    @ObservationIgnored
    weak var dragHostView: SidebarDragHostNSView?

    @ObservationIgnored
    var sidebarSize: CGSize = CGSize(width: 224, height: 600)
    @ObservationIgnored
    var scrollAreaFrame: CGRect = .zero

    @ObservationIgnored
    var gridSectionFrame: CGRect = .zero
    @ObservationIgnored
    var gridTileSize: CGSize = CGSize(width: 98, height: 46)
    @ObservationIgnored
    var gridColumns: Int = 2
    @ObservationIgnored
    var gridSpacing: CGFloat = 7
    @ObservationIgnored
    var gridIconSize: CGFloat = 19

    @ObservationIgnored
    var pinnedHeaderFrame: CGRect = .zero
    @ObservationIgnored
    var pinnedSectionFrame: CGRect = .zero
    @ObservationIgnored
    var pinnedTopTabsFrame: CGRect = .zero
    @ObservationIgnored
    var todayDividerFrame: CGRect = .zero
    @ObservationIgnored
    var todaySectionFrame: CGRect = .zero

    @ObservationIgnored
    var folderRowFrames: [UUID: CGRect] = [:]
    @ObservationIgnored
    var folderTabsFrames: [UUID: CGRect] = [:]

    @ObservationIgnored
    var rowWidth: CGFloat = 208
    @ObservationIgnored
    var rowHeight: CGFloat = 32
    @ObservationIgnored
    var rowSpacing: CGFloat = 4
    @ObservationIgnored
    var rowIconSize: CGFloat = 15
    @ObservationIgnored
    var sidebarFontSize: CGFloat = 13.5

    @ObservationIgnored
    nonisolated(unsafe) private var eventMonitor: Any?
    @ObservationIgnored
    nonisolated(unsafe) private var resignActiveObserver: NSObjectProtocol?
    @ObservationIgnored
    private var autoScrollTimer: Timer?
    @ObservationIgnored
    private weak var activeStore: BrowserStore?

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
    }

    var draggingTabID: UUID? {
        draggingTabIDs.first
    }

    var isDragging: Bool {
        !draggingTabIDs.isEmpty || draggingFolderID != nil
    }

    var isDraggingTabs: Bool {
        !draggingTabIDs.isEmpty
    }

    var isHoveringGrid: Bool {
        if case .favorites = previewTarget { return true }
        return false
    }

    func isDraggingTab(_ id: UUID) -> Bool {
        draggingTabIDs.contains(id)
    }

    // MARK: - Geometry Registration

    func registerFolderRowFrame(_ frame: CGRect, for folderID: UUID) {
        if frame.height > 0 {
            folderRowFrames[folderID] = frame
        }
    }

    func registerFolderTabsFrame(_ frame: CGRect, for folderID: UUID) {
        folderTabsFrames[folderID] = frame
    }

    func unregisterFolderFrames(for folderID: UUID) {
        folderRowFrames.removeValue(forKey: folderID)
        folderTabsFrames.removeValue(forKey: folderID)
    }

    // MARK: - Drag Lifecycle

    func beginTabDrag(
        ids: [UUID],
        visual: DraggedTabVisual,
        store: BrowserStore,
        itemFrameInSidebar: CGRect,
        cursorInSidebar: CGPoint,
        installMonitors: Bool = true
    ) {
        guard !ids.isEmpty else { return }
        stopMonitors()
        activeStore = store

        if !visual.startedAsTile, itemFrameInSidebar.height > 16 {
            rowHeight = itemFrameInSidebar.height
            rowWidth = itemFrameInSidebar.width
        } else if visual.startedAsTile, itemFrameInSidebar.width > 16, itemFrameInSidebar.height > 16 {
            gridTileSize = itemFrameInSidebar.size
        }

        let initial = ids.first.flatMap { initialTarget(for: $0, in: store) }
        draggingTabIDs = ids
        draggingFolderID = nil
        draggedTabVisual = visual
        draggedFolderVisual = nil
        hoverTargetFolderID = nil
        folderDropTargetParentNil = false
        previewTarget = initial
        dragLocation = cursorInSidebar
        dragGrabOffset = CGPoint(
            x: itemFrameInSidebar.midX - cursorInSidebar.x,
            y: itemFrameInSidebar.midY - cursorInSidebar.y
        )

        if installMonitors {
            installDragMonitors(store: store)
        }
    }

    func beginFolderDrag(
        folderID: UUID,
        visual: DraggedFolderVisual,
        store: BrowserStore,
        itemFrameInSidebar: CGRect,
        cursorInSidebar: CGPoint,
        installMonitors: Bool = true
    ) {
        stopMonitors()
        activeStore = store

        if itemFrameInSidebar.height > 16 {
            rowHeight = itemFrameInSidebar.height
            rowWidth = itemFrameInSidebar.width
        }

        draggingFolderID = folderID
        draggingTabIDs = []
        draggedTabVisual = nil
        draggedFolderVisual = visual
        previewTarget = nil
        hoverTargetFolderID = nil
        folderDropTargetParentNil = false
        dragLocation = cursorInSidebar
        dragGrabOffset = CGPoint(
            x: itemFrameInSidebar.midX - cursorInSidebar.x,
            y: itemFrameInSidebar.midY - cursorInSidebar.y
        )

        if installMonitors {
            installDragMonitors(store: store)
        }
    }

    func updateDrag(at cursorInSidebar: CGPoint, store: BrowserStore) {
        guard isDragging else { return }
        dragLocation = cursorInSidebar
        syncAutoScrollTimer()

        if isDraggingTabs {
            let resolution = resolveTabDropTarget(at: cursorInSidebar, store: store)
            if resolution.hoverFolderID != hoverTargetFolderID {
                hoverTargetFolderID = resolution.hoverFolderID
            }
            if let nextTarget = resolution.target, nextTarget != previewTarget {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                    previewTarget = nextTarget
                }
            }
        } else if let draggedFolderID = draggingFolderID {
            let targetFolder = resolveFolderDropTarget(at: cursorInSidebar, excluding: draggedFolderID, store: store)
            if targetFolder != hoverTargetFolderID {
                hoverTargetFolderID = targetFolder
            }
            folderDropTargetParentNil = (targetFolder == nil) &&
                (cursorInSidebar.y >= pinnedHeaderFrame.minY && cursorInSidebar.y <= max(pinnedSectionFrame.maxY, todayDividerFrame.minY))
        }
    }

    @discardableResult
    func finishDrag(store: BrowserStore) -> Bool {
        stopMonitors()
        if isDraggingTabs {
            return commitTabDrop(into: store)
        }
        if let draggedFolderID = draggingFolderID {
            let targetFolder = hoverTargetFolderID
            let moveToTopLevel = folderDropTargetParentNil
            endDrag(animated: false)
            if let targetFolder, targetFolder != draggedFolderID {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.reorderFolder(draggedFolderID, onto: targetFolder)
                }
                return true
            } else if moveToTopLevel {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.moveFolder(draggedFolderID, intoParent: nil)
                }
                return true
            }
            return false
        }
        endDrag(animated: true)
        return false
    }

    func cancelDrag() {
        stopMonitors()
        endDrag(animated: true)
    }

    func endDrag(animated: Bool = true) {
        stopMonitors()
        guard isDragging || previewTarget != nil || hoverTargetFolderID != nil || draggedTabVisual != nil || draggedFolderVisual != nil else {
            return
        }
        let reset = {
            self.draggingTabIDs = []
            self.draggingFolderID = nil
            self.previewTarget = nil
            self.hoverTargetFolderID = nil
            self.folderDropTargetParentNil = false
            self.draggedTabVisual = nil
            self.draggedFolderVisual = nil
            self.dragGrabOffset = .zero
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

    // MARK: - Deterministic Slot Resolution (Zero Ping-Pong Jitter)

    internal struct TabDropResolution: Equatable {
        let target: BrowserStore.SidebarTabDropTarget?
        let hoverFolderID: UUID?
    }

    internal func resolveTabDropTarget(at point: CGPoint, store: BrowserStore) -> TabDropResolution {
        let dragSet = Set(draggingTabIDs)
        let effectiveRowPitch = max(24.0, rowHeight + rowSpacing)

        // 1. Grid (Favorites) zone — check top region up to grid bottom (with slight hysteresis).
        if gridSectionFrame.height > 0 {
            let exitMargin: CGFloat = isHoveringGrid ? 8.0 : 2.0
            let gridBottom = gridSectionFrame.maxY + exitMargin
            if point.y <= gridBottom {
                let nonDraggedFavCount = store.sharedFavorites.filter { !dragSet.contains($0.id) }.count
                let currentFavIndex: Int?
                if case .favorites(let idx) = previewTarget { currentFavIndex = idx } else { currentFavIndex = nil }
                let idx = Self.computeGridInsertionIndex(
                    cursor: point,
                    gridFrame: gridSectionFrame,
                    tileSize: gridTileSize,
                    columns: gridColumns,
                    spacing: gridSpacing,
                    itemCount: nonDraggedFavCount,
                    currentIndex: currentFavIndex
                )
                return TabDropResolution(target: .favorites(index: idx), hoverFolderID: nil)
            }
        }

        // 2. Flow (Today) zone — below the divider separating Stock and Flow.
        let flowTopBoundary: CGFloat = {
            if todayDividerFrame.height > 0 {
                return todayDividerFrame.midY
            }
            if todaySectionFrame.height > 0 {
                return todaySectionFrame.minY - 12
            }
            return .greatestFiniteMagnitude
        }()

        if point.y >= flowTopBoundary {
            let nonDraggedTodayCount = store.activeSpace.todayTabs.filter { !dragSet.contains($0.id) }.count
            let currentTodayIdx: Int?
            if case .today(let idx) = previewTarget { currentTodayIdx = idx } else { currentTodayIdx = nil }
            let sectionMinY = todaySectionFrame.height > 0 ? todaySectionFrame.minY : flowTopBoundary
            let idx = Self.computeListInsertionIndex(
                cursorY: point.y,
                sectionMinY: sectionMinY,
                rowPitch: effectiveRowPitch,
                itemCount: nonDraggedTodayCount,
                currentIndex: currentTodayIdx
            )
            return TabDropResolution(target: .today(index: idx), hoverFolderID: nil)
        }

        // 3. Stock (Pinned) & Folders zone.
        let validFolders = store.activeSpace.folders
        let validFolderMap = Dictionary(uniqueKeysWithValues: validFolders.map { ($0.id, $0) })

        // 3a. Expanded folder child-tab lists (check deepest / smallest frames first).
        let candidateFolderTabAreas: [(UUID, CGRect)] = folderTabsFrames
            .compactMap { folderID, rect -> (UUID, CGRect)? in
                guard let folder = validFolderMap[folderID], folder.isExpanded, rect.height > 0 else { return nil }
                return (folderID, rect)
            }
            .sorted { $0.1.height < $1.1.height }

        for (folderID, rect) in candidateFolderTabAreas {
            if point.y >= rect.minY - 2 && point.y <= rect.maxY + 2 {
                let raw = store.activeSpace.tabs(inFolder: folderID)
                let nonDraggedCount = raw.filter { !dragSet.contains($0.id) }.count
                let currentIdx: Int?
                if case .pinned(let fid, let idx) = previewTarget, fid == folderID {
                    currentIdx = idx
                } else {
                    currentIdx = nil
                }
                let idx = Self.computeListInsertionIndex(
                    cursorY: point.y,
                    sectionMinY: rect.minY,
                    rowPitch: effectiveRowPitch,
                    itemCount: nonDraggedCount,
                    currentIndex: currentIdx
                )
                return TabDropResolution(target: .pinned(folderID: folderID, index: idx), hoverFolderID: nil)
            }
        }

        // 3b. Folder header rows (highlight folder & preview dropping into it).
        for (folderID, rect) in folderRowFrames where validFolderMap[folderID] != nil {
            if rect.height > 0 && point.y >= rect.minY && point.y <= rect.maxY {
                let folder = validFolderMap[folderID]!
                let raw = store.activeSpace.tabs(inFolder: folderID)
                let nonDraggedCount = raw.filter { !dragSet.contains($0.id) }.count
                let idx = folder.isExpanded ? 0 : nonDraggedCount
                return TabDropResolution(
                    target: .pinned(folderID: folderID, index: idx),
                    hoverFolderID: folderID
                )
            }
        }

        // 3c. Top-level Stock tabs (including hovering on the Space header row to drop at index 0).
        let nonDraggedPinnedCount = store.activeSpace.topLevelPinnedTabs.filter { !dragSet.contains($0.id) }.count
        if pinnedHeaderFrame.height > 0 && point.y <= pinnedHeaderFrame.maxY {
            return TabDropResolution(target: .pinned(folderID: nil, index: 0), hoverFolderID: nil)
        }
        let currentPinnedIdx: Int?
        if case .pinned(let fid, let idx) = previewTarget, fid == nil {
            currentPinnedIdx = idx
        } else {
            currentPinnedIdx = nil
        }
        let pinnedMinY: CGFloat = {
            if pinnedTopTabsFrame.height > 0 { return pinnedTopTabsFrame.minY }
            if pinnedSectionFrame.height > 0 { return pinnedSectionFrame.minY }
            return pinnedHeaderFrame.maxY
        }()
        let idx = Self.computeListInsertionIndex(
            cursorY: point.y,
            sectionMinY: pinnedMinY,
            rowPitch: effectiveRowPitch,
            itemCount: nonDraggedPinnedCount,
            currentIndex: currentPinnedIdx
        )
        return TabDropResolution(target: .pinned(folderID: nil, index: idx), hoverFolderID: nil)
    }

    internal func resolveFolderDropTarget(at point: CGPoint, excluding draggedFolderID: UUID, store: BrowserStore) -> UUID? {
        let validIDs = Set(store.activeSpace.folders.map(\.id))
        for (folderID, rect) in folderRowFrames where folderID != draggedFolderID && validIDs.contains(folderID) {
            if rect.height > 0 && point.y >= rect.minY && point.y <= rect.maxY {
                return folderID
            }
        }
        return nil
    }

    internal static func computeListInsertionIndex(
        cursorY: CGFloat,
        sectionMinY: CGFloat,
        rowPitch: CGFloat,
        itemCount: Int,
        currentIndex: Int?,
        hysteresis: CGFloat = 4.0
    ) -> Int {
        guard itemCount > 0, rowPitch > 0 else { return 0 }
        let relY = cursorY - sectionMinY
        let rawIdx = min(max(0, Int(floor(relY / rowPitch))), itemCount)
        guard let cur = currentIndex, rawIdx != cur else {
            return rawIdx
        }
        if rawIdx > cur {
            let boundary = CGFloat(cur + 1) * rowPitch + hysteresis
            if relY < boundary {
                return cur
            }
        } else {
            let boundary = CGFloat(cur) * rowPitch - hysteresis
            if relY > boundary {
                return cur
            }
        }
        return rawIdx
    }

    internal static func computeGridInsertionIndex(
        cursor: CGPoint,
        gridFrame: CGRect,
        tileSize: CGSize,
        columns: Int,
        spacing: CGFloat,
        itemCount: Int,
        currentIndex: Int?,
        hysteresis: CGFloat = 5.0
    ) -> Int {
        guard itemCount > 0 else { return 0 }
        let cols = max(2, columns)
        let colPitch = max(24.0, tileSize.width + spacing)
        let rowPitch = max(24.0, tileSize.height + spacing)

        let relX = cursor.x - gridFrame.minX
        let relY = cursor.y - gridFrame.minY

        let rawCol = min(max(0, Int(floor(relX / colPitch))), cols - 1)
        let rawRow = max(0, Int(floor(relY / rowPitch)))
        let rawIdx = min(max(0, rawRow * cols + rawCol), itemCount)

        guard let cur = currentIndex, rawIdx != cur else {
            return rawIdx
        }
        let curRow = cur / cols
        let curCol = cur % cols

        // Hysteresis on grid cell transitions prevents flicker right on tile edges.
        if rawRow == curRow {
            if rawCol > curCol {
                let bx = CGFloat(curCol + 1) * colPitch + hysteresis
                if relX < bx { return cur }
            } else if rawCol < curCol {
                let bx = CGFloat(curCol) * colPitch - hysteresis
                if relX > bx { return cur }
            }
        } else if rawRow > curRow {
            let by = CGFloat(curRow + 1) * rowPitch + hysteresis
            if relY < by { return cur }
        } else {
            let by = CGFloat(curRow) * rowPitch - hysteresis
            if relY > by { return cur }
        }

        return rawIdx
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

    // MARK: - Window-Level Pointer Tracking Monitors

    private func installDragMonitors(store: BrowserStore) {
        stopMonitors()
        activeStore = store

        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .keyDown]
        ) { [weak self] event in
            guard let self, self.isDragging else { return event }
            switch event.type {
            case .leftMouseDragged:
                guard let host = self.dragHostView, let window = host.window else { return event }
                let windowPt: NSPoint
                if event.window === window {
                    windowPt = event.locationInWindow
                } else {
                    windowPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                }
                let localPt = host.convert(windowPt, from: nil)
                self.updateDrag(at: localPt, store: store)
                return nil

            case .leftMouseUp:
                if let host = self.dragHostView, let window = host.window {
                    let windowPt = (event.window === window)
                        ? event.locationInWindow
                        : window.convertPoint(fromScreen: NSEvent.mouseLocation)
                    let localPt = host.convert(windowPt, from: nil)
                    self.updateDrag(at: localPt, store: store)
                }
                _ = self.finishDrag(store: store)
                return nil

            case .keyDown:
                if event.keyCode == 53 { // Escape cancels active drag cleanly
                    self.cancelDrag()
                    return nil
                }
                return event

            default:
                return event
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelDrag()
            }
        }

        syncAutoScrollTimer()
    }

    private func isCursorInAutoScrollEdgeBand() -> Bool {
        guard isDragging, eventMonitor != nil, scrollAreaFrame.height > 80 else { return false }
        let edgeBand: CGFloat = 28.0
        let inTopBand = dragLocation.y < scrollAreaFrame.minY + edgeBand && dragLocation.y >= scrollAreaFrame.minY - 24
        let inBottomBand = dragLocation.y > scrollAreaFrame.maxY - edgeBand && dragLocation.y <= scrollAreaFrame.maxY + 24
        return inTopBand || inBottomBand
    }

    /// Runs the 60Hz auto-scroll timer ONLY while the pointer is actually inside a scroll edge band
    /// (zero idle timer wakeups during normal dragging).
    private func syncAutoScrollTimer() {
        if isCursorInAutoScrollEdgeBand() {
            if autoScrollTimer == nil {
                autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.stepAutoScrollIfNeeded()
                    }
                }
            }
        } else if let timer = autoScrollTimer {
            timer.invalidate()
            autoScrollTimer = nil
        }
    }

    private func stepAutoScrollIfNeeded() {
        guard isDragging,
              scrollAreaFrame.height > 80,
              let host = dragHostView,
              let store = activeStore else {
            return
        }
        let edgeBand: CGFloat = 28.0
        var deltaY: CGFloat = 0
        if dragLocation.y < scrollAreaFrame.minY + edgeBand && dragLocation.y >= scrollAreaFrame.minY - 24 {
            let ratio = max(0, min(1, (scrollAreaFrame.minY + edgeBand - dragLocation.y) / edgeBand))
            deltaY = -6.0 * (0.35 + ratio * 0.65)
        } else if dragLocation.y > scrollAreaFrame.maxY - edgeBand && dragLocation.y <= scrollAreaFrame.maxY + 24 {
            let ratio = max(0, min(1, (dragLocation.y - (scrollAreaFrame.maxY - edgeBand)) / edgeBand))
            deltaY = 6.0 * (0.35 + ratio * 0.65)
        }
        guard abs(deltaY) > 0.1, let scrollView = host.findSidebarScrollView() else { return }
        let clipView = scrollView.contentView
        guard let docView = scrollView.documentView else { return }
        let maxY = max(0, docView.bounds.height - clipView.bounds.height)
        let currentOrigin = clipView.bounds.origin
        let nextY = min(max(0, currentOrigin.y + deltaY), maxY)
        if abs(nextY - currentOrigin.y) > 0.1 {
            clipView.scroll(to: NSPoint(x: currentOrigin.x, y: nextY))
            scrollView.reflectScrolledClipView(clipView)
            updateDrag(at: dragLocation, store: store)
        }
    }

    private func stopMonitors() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        activeStore = nil
    }
}

internal enum DropSectionKind {
    case favorites
    case pinned(folderID: UUID?)
    case today
}

// MARK: - Sidebar Coordinate Host NSView (Top-Left Flipped Coordinates Matching SwiftUI)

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

internal final class SidebarDragHostNSView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func findSidebarScrollView() -> NSScrollView? {
        guard let root = superview else { return nil }
        return Self.findScrollView(in: root)
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView {
            return sv
        }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) {
                return found
            }
        }
        return nil
    }
}

// MARK: - AppKit Click + Double-Click + Shift/Cmd-Click + Live Drag Trigger Overlay

internal struct SidebarItemInteractionOverlay: NSViewRepresentable {
    let dragSession: SidebarDragSession
    let onClick: @MainActor (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (@MainActor () -> Void)? = nil
    let onStartDrag: @MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool

    func makeNSView(context: Context) -> SidebarItemInteractionNSView {
        let view = SidebarItemInteractionNSView()
        view.dragSession = dragSession
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.onStartDrag = onStartDrag
        return view
    }

    func updateNSView(_ nsView: SidebarItemInteractionNSView, context: Context) {
        nsView.dragSession = dragSession
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onStartDrag = onStartDrag
    }
}

internal final class SidebarItemInteractionNSView: NSView {
    weak var dragSession: SidebarDragSession?
    var onClick: (@MainActor (NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    var onStartDrag: (@MainActor (_ itemFrameInSidebar: CGRect, _ cursorInSidebar: CGPoint) -> Bool)?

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

        guard let host = dragSession?.dragHostView, host.window != nil else { return }
        let itemRectInWindow = convert(bounds, to: nil)
        let itemRectInSidebar = host.convert(itemRectInWindow, from: nil)
        let cursorInSidebar = host.convert(event.locationInWindow, from: nil)

        if onStartDrag?(itemRectInSidebar, cursorInSidebar) == true {
            didStartDrag = true
            mouseDownPoint = nil
        }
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
}

// MARK: - Floating Drag Preview Overlay

internal struct SidebarFloatingDragOverlay: View {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let palette: SidebarThemePalette

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let tabVisual = dragSession.draggedTabVisual {
                FloatingDraggedTabCard(
                    store: store,
                    visual: tabVisual,
                    asTile: dragSession.isHoveringGrid,
                    dragLocation: dragSession.dragLocation,
                    grabOffset: dragSession.dragGrabOffset,
                    rowWidth: max(140, dragSession.rowWidth),
                    rowHeight: max(28, dragSession.rowHeight),
                    rowIconSize: dragSession.rowIconSize,
                    tileSize: dragSession.gridTileSize,
                    tileIconSize: dragSession.gridIconSize,
                    fontSize: dragSession.sidebarFontSize,
                    palette: palette
                )
            } else if let folderVisual = dragSession.draggedFolderVisual {
                FloatingDraggedFolderCard(
                    store: store,
                    visual: folderVisual,
                    dragLocation: dragSession.dragLocation,
                    grabOffset: dragSession.dragGrabOffset,
                    rowWidth: max(140, dragSession.rowWidth),
                    rowHeight: max(28, dragSession.rowHeight),
                    iconSize: dragSession.rowIconSize,
                    fontSize: dragSession.sidebarFontSize,
                    palette: palette
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct FloatingDraggedTabCard: View {
    let store: BrowserStore
    let visual: DraggedTabVisual
    let asTile: Bool
    let dragLocation: CGPoint
    let grabOffset: CGPoint
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let rowIconSize: CGFloat
    let tileSize: CGSize
    let tileIconSize: CGFloat
    let fontSize: CGFloat
    let palette: SidebarThemePalette

    @State private var hasLifted: Bool = false

    private var tileAccent: Color {
        visual.cachedTileAccent ?? palette.primaryText.opacity(palette.isDarkTheme ? 0.52 : 0.36)
    }

    var body: some View {
        let targetTileWidth = max(48, tileSize.width)
        let targetTileHeight = max(38, tileSize.height)
        let cardWidth = asTile ? targetTileWidth : rowWidth
        let cardHeight = asTile ? targetTileHeight : rowHeight
        let cornerRadius: CGFloat = asTile ? 10 : 8
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        let baseIconSize = max(tileIconSize, rowIconSize)
        let iconScale = asTile
            ? (tileIconSize / max(1, baseIconSize))
            : (rowIconSize / max(1, baseIconSize))
        let rowIconLeading: CGFloat = 10
        let iconOffsetX: CGFloat = asTile
            ? (cardWidth - baseIconSize) / 2
            : rowIconLeading - (baseIconSize - rowIconSize) / 2

        // Keep exact grab point in the starting shape, and glide smoothly to center
        // when morphing into the opposite shape so the card always sits naturally under the pointer.
        let clampedTabOffset = CGPoint(
            x: min(max(grabOffset.x, -rowWidth * 0.46), rowWidth * 0.46),
            y: min(max(grabOffset.y, -rowHeight * 0.45), rowHeight * 0.45)
        )
        let clampedTileOffset = CGPoint(
            x: min(max(grabOffset.x, -targetTileWidth * 0.42), targetTileWidth * 0.42),
            y: min(max(grabOffset.y, -targetTileHeight * 0.42), targetTileHeight * 0.42)
        )
        let activeOffset: CGPoint = {
            if visual.startedAsTile {
                return asTile ? clampedTileOffset : .zero
            } else {
                return asTile ? .zero : clampedTabOffset
            }
        }()

        ZStack(alignment: .leading) {
            // Title text fades and scales cleanly inside the clipped morphing container.
            Text(visual.title)
                .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(palette.primaryText)
                .frame(maxWidth: max(20, rowWidth - (rowIconLeading + rowIconSize + 20)), alignment: .leading)
                .offset(x: rowIconLeading + rowIconSize + 8)
                .opacity(asTile ? 0.0 : 1.0)
                .scaleEffect(asTile ? 0.84 : 1.0, anchor: .leading)

            // Single persistent FaviconView glides from left edge to tile center while resizing.
            FaviconView(
                host: visual.host,
                iconURL: visual.iconURL,
                fallbackText: visual.title,
                size: baseIconSize,
                isDarkBackground: palette.isDarkTheme
            )
            .scaleEffect(iconScale)
            .offset(x: iconOffsetX)
        }
        .frame(width: cardWidth, height: cardHeight, alignment: .leading)
        .background {
            ZStack {
                shape.fill(
                    palette.isDarkTheme
                        ? Color(.sRGB, red: 0.17, green: 0.18, blue: 0.22, opacity: asTile ? 0.96 : 0.94)
                        : Color(.sRGB, red: 0.97, green: 0.97, blue: 0.99, opacity: 0.97)
                )
                shape.fill(tileAccent.opacity(asTile ? (palette.isDarkTheme ? 0.18 : 0.11) : 0.0))
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                asTile
                    ? tileAccent.opacity(palette.isDarkTheme ? 0.65 : 0.55)
                    : (palette.isDarkTheme ? Color.white.opacity(0.22) : Color.black.opacity(0.14)),
                lineWidth: asTile ? 1.25 : 0.9
            )
        }
        .overlay(alignment: asTile ? .topTrailing : .trailing) {
            if visual.count > 1 {
                Text("\(visual.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.isDarkTheme ? .black.opacity(0.88) : .white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(palette.primaryText.opacity(0.9), in: Capsule())
                    .padding(asTile ? 4 : 6)
            }
        }
        .scaleEffect(hasLifted ? 1.03 : 1.0)
        .shadow(
            color: .black.opacity(palette.isDarkTheme ? 0.46 : 0.22),
            radius: asTile ? 14 : 12,
            y: asTile ? 6 : 5
        )
        .offset(x: activeOffset.x, y: activeOffset.y)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: asTile)
        .animation(.spring(response: 0.20, dampingFraction: 0.78), value: hasLifted)
        .position(dragLocation)
        .onAppear {
            hasLifted = true
        }
    }
}

private struct FloatingDraggedFolderCard: View {
    let store: BrowserStore
    let visual: DraggedFolderVisual
    let dragLocation: CGPoint
    let grabOffset: CGPoint
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let iconSize: CGFloat
    let fontSize: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            ArcFolderIconView(isOpen: visual.isExpanded, size: max(18, iconSize + 4))
            Text(visual.name)
                .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                .lineLimit(1)
                .foregroundStyle(palette.primaryText)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .frame(width: rowWidth, height: rowHeight)
        .background {
            shape.fill(
                palette.isDarkTheme
                    ? Color(.sRGB, red: 0.17, green: 0.18, blue: 0.22, opacity: 0.94)
                    : Color(.sRGB, red: 0.97, green: 0.97, blue: 0.99, opacity: 0.96)
            )
        }
        .overlay {
            shape.strokeBorder(
                palette.isDarkTheme ? Color.white.opacity(0.22) : Color.black.opacity(0.14),
                lineWidth: 0.9
            )
        }
        .shadow(color: .black.opacity(palette.isDarkTheme ? 0.45 : 0.22), radius: 12, y: 5)
        .position(x: dragLocation.x + grabOffset.x, y: dragLocation.y + grabOffset.y)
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
