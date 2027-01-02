import AppKit
import Observation
import SwiftUI
import Testing
@testable import ArchCore

/// 1 か所の変化で、関係のない画面まで計算し直さないことを確かめる。
@Suite("Redraw scope", .serialized)
@MainActor
struct RedrawScopeTests {
    private final class Flag: @unchecked Sendable { var isSet = false }

    private func makeStore(todayTabs count: Int) -> (BrowserStore, [UUID]) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-redraw-\(UUID().uuidString)/state.json")
        let store = BrowserStore(stateFileURL: url, enableWebKitCompilation: false)
        store.appearanceSettings.delightLevel = .off
        let tabs = (0..<count).map { BrowserTab(title: "T\($0)", urlString: "https://e\($0).example/") }
        store.activeSpaceID = store.spaces[0].id
        store.sharedFavorites = []
        store.spaces[0].folders = []
        store.spaces[0].tabs = tabs
        store.spaces[0].activeTabID = tabs.first?.id
        return (store, tabs.map(\.id))
    }

    /// `read` で見た値が、`change` によって変わったと知らされるか。
    private func notifies(_ read: () -> Void, _ change: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.isSet = true }
        change()
        return flag.isSet
    }

    @Test("題名の変化は、窓の枠と別スペースの一覧に伝わらない")
    func titles() {
        let (store, ids) = makeStore(todayTabs: 3)
        let other = store.spaces[1].tabs[0].id
        let chrome = {
            _ = (store.spaceOutlines, store.activeSpaceOutline, store.activeTabID, store.activeSplit, store.activeURL)
        }
        #expect(!notifies(chrome) { store.updateTabMetadata(tabID: ids[1], title: "new", urlString: nil) })
        #expect(!notifies(chrome) { store.updateTabMetadata(tabID: other, title: "new", urlString: nil) })
        #expect(!notifies({ _ = store.chrome.activeSpace }) {
            store.updateTabMetadata(tabID: other, title: "newer", urlString: nil)
        })
        #expect(notifies({ _ = store.chrome.activeSpace }) {
            store.updateTabMetadata(tabID: ids[1], title: "newer", urlString: nil)
        })
        #expect(notifies(chrome) { store.spaces[0].name = "renamed" })
        #expect(notifies(chrome) { store.spaces[0].activeTabID = ids[2] })
        #expect(store.activeTabID == ids[2] && store.activeSpaceOutline.name == "renamed")
    }

    @Test("タブの状態は、そのタブの行だけに伝わる")
    func tabStatus() {
        let (store, ids) = makeStore(todayTabs: 3)
        let row = { (id: UUID) in {
            _ = (store.isTabLoaded(id), store.isTabMuted(id), store.isTabMultiSelected(id))
            _ = (store.pulses.token(for: id), store.pulses.isActive(id))
        } }
        let changes: [(UUID) -> Void] = [
            { store.loadedTabIDs.insert($0) }, { store.mutedTabIDs.insert($0) }, { store.pulses.trigger($0) }
        ]
        for change in changes {
            #expect(!notifies(row(ids[0])) { change(ids[1]) })
            #expect(notifies(row(ids[2])) { change(ids[2]) })
        }
        store.selectedTabIDs = [ids[0]]
        #expect(!store.isTabMultiSelected(ids[0]))
        store.selectedTabIDs.insert(ids[1])
        #expect(store.isTabMultiSelected(ids[0]) && store.isTabMultiSelected(ids[1]))
        #expect(!notifies(row(ids[0])) { store.selectedTabIDs.insert(ids[2]) })
        store.selectedTabIDs = [ids[2]]
        #expect(ids.allSatisfy { !store.isTabMultiSelected($0) })
    }

    @Test("ダウンロードの進捗は、件数だけを見る画面に伝わらない")
    func downloads() {
        let (store, _) = makeStore(todayTabs: 1)
        let item = DownloadItem(filename: "a.zip")
        let counts = { _ = (store.chrome.hasDownloads, store.activeDownloadCount) }
        #expect(notifies(counts) { store.downloads = [item] })
        var next = item
        next.receivedBytes = 10
        #expect(!notifies(counts) { store.downloads = [next] })
        next.status = .completed
        #expect(notifies(counts) { store.downloads = [next] })
        #expect(store.chrome.hasDownloads && store.activeDownloadCount == 0)
    }

    @Test("進捗の通知は、前の分を伝えるまで受け付けない")
    func progressGate() {
        let gate = ProgressGate()
        #expect(gate.enter())
        #expect(!gate.enter())
        gate.leave()
        #expect(gate.enter())
    }

    private final class CountingWindow: NSWindow {
        var passes = 0
        override func updateConstraintsIfNeeded() {
            passes += 1
            super.updateConstraintsIfNeeded()
        }
    }

    private func page(in view: NSView) -> SidebarPageHostingView? {
        (view as? SidebarPageHostingView) ?? view.subviews.lazy.compactMap { page(in: $0) }.first
    }

    private func slides(in layer: CALayer) -> Set<String> {
        (layer.sublayers ?? []).reduce(into: Set((layer.animationKeys() ?? []).filter { $0.hasPrefix("rowSlide") })) {
            $0.formUnion(slides(in: $1))
        }
    }

    @Test("閉じた時と選んだ時は、毎コマ配置をやり直さずに動く")
    func rowSlides() async throws {
        let (store, ids) = makeStore(todayTabs: 12)
        let window = CountingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 800),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let content = NSHostingView(rootView: SidebarView(store: store).environment(SidebarSwipeState()))
        window.contentView = content
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(900))
        let root = try #require(page(in: content)?.layer)
        let animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        for change in [{ store.deleteTab(ids[3]) }, { store.spaces[0].activeTabID = ids[8] }] {
            let before = slides(in: root)
            window.passes = 0
            change()
            var appeared = false
            for _ in 0..<60 where !appeared {
                try await Task.sleep(for: .milliseconds(5))
                appeared = !slides(in: root).subtracting(before).isEmpty
            }
            #expect(appeared == animates)
            try await Task.sleep(for: .milliseconds(700))
            // SwiftUI に動かさせていた時は、1 つ閉じるだけで 80 回を超えた。
            #expect(window.passes <= 15)
        }
    }

    private func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }

    @Test("幅の変更とタブのドラッグは、動かしている間に配置をやり直さない")
    func drags() async throws {
        let (store, ids) = makeStore(todayTabs: 8)
        store.isCommandBarPresented = false
        let window = CountingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let content = NSHostingView(rootView: MainWindowView(store: store))
        window.contentView = content
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(1500))

        // 幅: 線だけが動き、離した時に一度だけ変わる。範囲の外へは出ない。
        let handle = try #require(first(ResizeDividerNSView.self, in: content))
        let start = handle.convert(NSPoint(x: 3, y: 300), to: nil)
        func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x + dx, y: start.y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        let width = store.sidebarWidth
        window.passes = 0
        handle.mouseDown(with: try mouse(.leftMouseDown, 0))
        for step in 1...10 {
            handle.mouseDragged(with: try mouse(.leftMouseDragged, CGFloat(step * 4)))
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(store.sidebarWidth == width && handle.line != nil)
        #expect(window.passes <= 3)
        handle.mouseUp(with: try mouse(.leftMouseUp, 40))
        #expect(store.sidebarWidth == width + 40 && handle.line == nil)
        handle.mouseDown(with: try mouse(.leftMouseDown, 0))
        handle.mouseDragged(with: try mouse(.leftMouseDragged, 900))
        handle.mouseUp(with: try mouse(.leftMouseUp, 900))
        #expect(store.sidebarWidth == 380)
        try await Task.sleep(for: .milliseconds(500))

        // タブ: カードの移動では配置せず、別の行へ移った時も毎コマは配置しない。
        let host = try #require(first(SidebarDragHostNSView.self, in: content))
        let session = try #require(host.dragSession)
        var row = CGRect.zero
        SidebarItemInteractionNSView.forEachRow(in: content) {
            if $0 == ids[5] { row = host.convert($1.convert($1.bounds, to: nil), from: nil) }
        }
        let visual = DraggedTabVisual(
            tabID: ids[5], title: "T5", host: nil, iconURL: nil, count: 1, isDarkBackground: false, startedAsTile: false
        )
        session.beginTabDrag(
            ids: [ids[5]], visual: visual, store: store, itemFrameInSidebar: row,
            cursorInSidebar: CGPoint(x: row.midX, y: row.midY), installMonitors: false
        )
        defer { session.cancelDrag() }
        try await Task.sleep(for: .milliseconds(700))
        #expect(session.dragCard != nil)
        window.passes = 0
        for step in 1...10 {
            session.updateDrag(at: CGPoint(x: row.midX + CGFloat(step), y: row.midY), store: store)
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(window.passes <= 3)
        window.passes = 0
        session.updateDrag(at: CGPoint(x: row.midX, y: row.midY - row.height * 3), store: store)
        #expect(session.previewTarget != .today(index: 5))
        try await Task.sleep(for: .milliseconds(600))
        #expect(window.passes <= 12)
    }

    @Test("サイドバーの開閉・フォルダ・グリッドの動きは、毎コマ配置をやり直さない")
    func chromeMotion() async throws {
        let (store, ids) = makeStore(todayTabs: 8)
        store.isCommandBarPresented = false
        let folder = TabFolder(name: "F", isExpanded: true)
        store.spaces[0].folders = [folder]
        store.spaces[0].tabs.append(BrowserTab(title: "P", urlString: "https://p.example/", folderID: folder.id))
        store.sharedFavorites = (0..<4).map { BrowserTab(title: "G\($0)", urlString: "https://g\($0).example/", isFavorite: true) }
        let window = CountingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let content = NSHostingView(rootView: MainWindowView(store: store))
        window.contentView = content
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(1800))

        // SwiftUI に動かさせていた時は、どれも 22〜62 回。
        func passes(_ change: () -> Void) async throws -> Int {
            window.passes = 0
            change()
            try await Task.sleep(for: .milliseconds(450))
            return window.passes
        }
        #expect(try await passes { store.toggleFolderExpanded(id: folder.id) } <= 12)
        #expect(try await passes { store.toggleFolderExpanded(id: folder.id) } <= 12)
        #expect(try await passes { store.beginFolderRename(folderID: folder.id) } <= 14)
        #expect(try await passes { store.cancelInlineFolderRename(folderID: folder.id) } <= 12)

        let session = try #require(first(SidebarDragHostNSView.self, in: content)?.dragSession)
        let visual = DraggedTabVisual(
            tabID: ids[2], title: "T2", host: nil, iconURL: nil, count: 1, isDarkBackground: false, startedAsTile: false
        )
        session.beginTabDrag(
            ids: [ids[2]], visual: visual, store: store, itemFrameInSidebar: CGRect(x: 8, y: 500, width: 208, height: 32),
            cursorInSidebar: CGPoint(x: 100, y: 516), installMonitors: false
        )
        try await Task.sleep(for: .milliseconds(300))
        let grid = CGPoint(x: session.gridSectionFrame.minX + 20, y: session.gridSectionFrame.minY + 20)
        #expect(try await passes { session.updateDrag(at: grid, store: store) } <= 14)
        #expect(session.isHoveringGrid)
        #expect(try await passes { session.cancelDrag() } <= 14)

        #expect(try await passes { store.toggleSidebar() } <= 10)
        #expect(!store.isSidebarVisible)
        store.showSidebarPeek(true)
        try await Task.sleep(for: .milliseconds(700))
        #expect(store.isSidebarPeekVisible)
        // 戻りかけてすぐ出し直した時は、消さない。
        store.showSidebarPeek(false)
        store.showSidebarPeek(true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(store.isSidebarPeekVisible)
        #expect(try await passes { store.showSidebarPeek(false) } <= 14)
        #expect(!store.isSidebarPeekVisible)
    }

    @Test("窓とサイドバーの画面は、SwiftUI に動かさせない")
    func noSwiftUIMotionInMainWindow() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ArchCore/Views").standardizedFileURL
        // カードだけの小さな面で動くので、配置は外へ広がらない。
        let allowed = ["SidebarFloatingDragOverlay.swift"]
        let watched = try FileManager.default.contentsOfDirectory(atPath: views.path).filter { name in
            ["Sidebar", "MainWindow", "WebCanvas", "SplitPane", "Toast", "TabFeedback", "CommandBar"]
                .contains { name.hasPrefix($0) } && !allowed.contains(name)
        }
        #expect(watched.count > 10)
        for name in watched {
            let source = try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            for call in ["withAnimation(", ".transition(", ".animation(."] {
                #expect(!source.contains(call), "\(name): \(call)")
            }
        }
    }
}
