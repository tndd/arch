import AppKit
import SwiftUI

internal enum SidebarDragSpace {
    static let name = "archSidebarDragSpace"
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
    /// SwiftUI には見せない。1 移動ごとに一覧を更新せず、カードの位置だけを直接動かす。
    @ObservationIgnored var dragLocation: CGPoint = .zero {
        didSet { dragCard?.follow(dragLocation) }
    }
    @ObservationIgnored weak var dragCard: SidebarDragCardNSView?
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

    /// 選択中の一覧。区画とフォルダの位置はこの一覧の中で測り、スクロールしても変わらない。
    @ObservationIgnored
    weak var pageView: NSView?
    @ObservationIgnored
    var sections = SidebarSectionFrames()

    var pinnedHeaderFrame: CGRect {
        get { sections.pinnedHeader }
        set { sections.pinnedHeader = newValue }
    }
    var pinnedSectionFrame: CGRect {
        get { sections.pinned }
        set { sections.pinned = newValue }
    }
    var pinnedTopTabsFrame: CGRect {
        get { sections.pinnedTopTabs }
        set { sections.pinnedTopTabs = newValue }
    }
    var todayDividerFrame: CGRect {
        get { sections.todayDivider }
        set { sections.todayDivider = newValue }
    }
    var todaySectionFrame: CGRect {
        get { sections.today }
        set { sections.today = newValue }
    }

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

    /// サイドバー上の位置を、選択中の一覧の中での位置に直す。
    private func pointInPage(_ point: CGPoint) -> CGPoint {
        guard let pageView, let dragHostView, pageView.window != nil, pageView.window === dragHostView.window else { return point }
        let local = pageView.convert(point, from: dragHostView)
        return CGPoint(x: local.x - SidebarSpacePagerNSView.halo, y: local.y - SidebarSpacePagerNSView.halo)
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
                if previewTarget?.isGrid == false, !nextTarget.isGrid {
                    // 配置は一度で済ませ、行の動きは `SidebarRowSlide` が付ける。
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { previewTarget = nextTarget }
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        previewTarget = nextTarget
                    }
                }
            }
        } else if let draggedFolderID = draggingFolderID {
            let targetFolder = resolveFolderDropTarget(at: cursorInSidebar, excluding: draggedFolderID, store: store)
            if targetFolder != hoverTargetFolderID {
                hoverTargetFolderID = targetFolder
            }
            let pageY = pointInPage(cursorInSidebar).y
            folderDropTargetParentNil = (targetFolder == nil) &&
                (pageY >= pinnedHeaderFrame.minY && pageY <= max(pinnedSectionFrame.maxY, todayDividerFrame.minY))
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

        let pagePoint = pointInPage(point)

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

        if pagePoint.y >= flowTopBoundary {
            let nonDraggedTodayCount = store.activeSpace.todayTabs.filter { !dragSet.contains($0.id) }.count
            let currentTodayIdx: Int?
            if case .today(let idx) = previewTarget { currentTodayIdx = idx } else { currentTodayIdx = nil }
            let sectionMinY = todaySectionFrame.height > 0 ? todaySectionFrame.minY : flowTopBoundary
            let idx = Self.computeListInsertionIndex(
                cursorY: pagePoint.y,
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
            if pagePoint.y >= rect.minY - 2 && pagePoint.y <= rect.maxY + 2 {
                let raw = store.activeSpace.tabs(inFolder: folderID)
                let nonDraggedCount = raw.filter { !dragSet.contains($0.id) }.count
                let currentIdx: Int?
                if case .pinned(let fid, let idx) = previewTarget, fid == folderID {
                    currentIdx = idx
                } else {
                    currentIdx = nil
                }
                let idx = Self.computeListInsertionIndex(
                    cursorY: pagePoint.y,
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
            if rect.height > 0 && pagePoint.y >= rect.minY && pagePoint.y <= rect.maxY {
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
        if pinnedHeaderFrame.height > 0 && pagePoint.y <= pinnedHeaderFrame.maxY {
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
            cursorY: pagePoint.y,
            sectionMinY: pinnedMinY,
            rowPitch: effectiveRowPitch,
            itemCount: nonDraggedPinnedCount,
            currentIndex: currentPinnedIdx
        )
        return TabDropResolution(target: .pinned(folderID: nil, index: idx), hoverFolderID: nil)
    }

    internal func resolveFolderDropTarget(at point: CGPoint, excluding draggedFolderID: UUID, store: BrowserStore) -> UUID? {
        let pagePoint = pointInPage(point)
        let validIDs = Set(store.activeSpace.folders.map(\.id))
        for (folderID, rect) in folderRowFrames where folderID != draggedFolderID && validIDs.contains(folderID) {
            if rect.height > 0 && pagePoint.y >= rect.minY && pagePoint.y <= rect.maxY {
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

extension BrowserStore.SidebarTabDropTarget {
    internal var isGrid: Bool {
        if case .favorites = self { true } else { false }
    }
}
