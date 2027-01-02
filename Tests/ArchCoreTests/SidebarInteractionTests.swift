import AppKit
import SwiftUI
import Testing
@testable import ArchCore

@Suite("SidebarInteraction", .serialized)
struct SidebarInteractionTests {
    private final class UnconstrainedTestWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            frameRect
        }
    }

    @MainActor
    private func makeTestStore() -> (BrowserStore, URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-sidebar-test-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        return (store, tempDir)
    }

    @MainActor
    private func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let matched = root as? T {
            result.append(matched)
        }
        for sub in root.subviews {
            result.append(contentsOf: findViews(of: type, in: sub))
        }
        return result
    }

    @MainActor
    private func makeSwipeWindow(store: BrowserStore, tabs: [Int], swipe: SidebarSwipeState = SidebarSwipeState()) -> (NSWindow, NSView) {
        store.sharedFavorites = []
        store.spaces = tabs.enumerated().map { index, count in
            var space = Space(name: "\(index)", themeColor: index == 1 ? .red : .blue)
            space.tabs = (0..<count).map {
                BrowserTab(title: "\(index)-\($0)", urlString: "https://example.com/\(index)/\($0)", isPinned: $0 == 1)
            }
            space.activeTabID = space.tabs.first?.id
            return space
        }
        store.activeSpaceID = store.spaces[0].id
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: SidebarView(store: store).environment(swipe))
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    /// 条件が整うまで待つ。利用者が操作中だと、左右の一覧の用意は少し先送りされる。
    @MainActor
    private func wait(_ seconds: Double = 10, until condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
    }

    @MainActor
    @Test("左右の一覧は静止中に用意し、切り替えても行を作り直さない (#200)")
    func spaceSwipeKeepsRows() async throws {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (window, host) = makeSwipeWindow(store: store, tabs: [5, 3, 1])
        defer { window.orderOut(nil); window.contentView = nil }
        let ids = store.spaces.map(\.id)
        let pager = try #require(findViews(of: SidebarSpacePagerNSView.self, in: host).first)
        let sidebar = try #require(findViews(of: SidebarDragHostNSView.self, in: host).first)
        let suspended = try #require(sidebar.isSwipeSuspendedProvider)
        store.presentCommandBar(mode: .newTab)
        #expect(!suspended())
        store.isSpaceEditorPresented = true
        #expect(suspended())
        store.isSpaceEditorPresented = false

        func rows(_ id: UUID) -> [SidebarItemInteractionNSView] {
            pager.page(for: id).map { findViews(of: SidebarItemInteractionNSView.self, in: $0) } ?? []
        }
        try await wait { rows(ids[1]).count == 3 }
        #expect(rows(ids[0]).count == 5)
        #expect(rows(ids[1]).count == 3)
        #expect(pager.page(for: ids[1])?.isHidden == true)
        #expect(pager.page(for: ids[2]) == nil)
        let firstHeight = pager.frame.height
        let (before, next) = (rows(ids[0]), rows(ids[1]))

        sidebar.onInteractiveSwipe?(.changed(progress: -0.6))
        #expect(pager.page(for: ids[1])?.isHidden == false)
        sidebar.onInteractiveSwipe?(.cancelled)
        try await wait { pager.page(for: ids[1])?.isHidden == true }
        #expect(store.activeSpaceID == ids[0])
        #expect(pager.page(for: ids[1])?.isHidden == true)

        sidebar.onInteractiveSwipe?(.changed(progress: -0.7))
        sidebar.onInteractiveSwipe?(.ended(targetOffset: 1))
        #expect(store.activeSpaceID == ids[1])
        #expect(store.isCommandBarPresented)
        try await wait { pager.page(for: ids[0])?.isHidden == true }
        host.layoutSubtreeIfNeeded()
        #expect(pager.page(for: ids[0])?.isHidden == true)
        #expect(rows(ids[0]).elementsEqual(before, by: ===))
        #expect(rows(ids[1]).elementsEqual(next, by: ===))
        try await wait { pager.frame.height < firstHeight }
        #expect(pager.frame.height < firstHeight)

        // 裏に回った一覧にも、次に見せる前に変更が届く。
        store.spaces[0].tabs.append(BrowserTab(title: "追加", urlString: "https://example.com/added"))
        try await wait { rows(ids[0]).count == 6 }
        #expect(rows(ids[0]).count == 6)

        store.presentCommandBar(mode: .editCurrentURL)
        #expect(!suspended())
        sidebar.onInteractiveSwipe?(.changed(progress: 0.3))
        sidebar.onInteractiveSwipe?(.cancelled)
        #expect(store.isCommandBarPresented)
        sidebar.onInteractiveSwipe?(.changed(progress: 0.7))
        sidebar.onInteractiveSwipe?(.ended(targetOffset: -1))
        #expect(store.activeSpaceID == ids[0])
        #expect(!store.isCommandBarPresented)
    }

    @MainActor
    @Test("離した後は見えていた位置から動き続け、アプリが忙しくても止まらない (#200)")
    func spaceSwipeLandsFromVisiblePosition() async throws {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let swipe = SidebarSwipeState()
        let (window, host) = makeSwipeWindow(store: store, tabs: [3, 3, 3], swipe: swipe)
        defer { window.orderOut(nil); window.contentView = nil }
        let ids = store.spaces.map(\.id)
        let pager = try #require(findViews(of: SidebarSpacePagerNSView.self, in: host).first)
        let sidebar = try #require(findViews(of: SidebarDragHostNSView.self, in: host).first)
        let width = sidebar.bounds.width
        try await wait { pager.page(for: ids[1]) != nil }
        func x(_ id: UUID) -> CGFloat {
            pager.page(for: id)?.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? .nan
        }

        sidebar.onInteractiveSwipe?(.changed(progress: -0.5))
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(30))
        #expect(abs(x(ids[0]) + width * 0.5) < 1)
        #expect(abs(x(ids[1]) - width * 0.5) < 1)

        sidebar.onInteractiveSwipe?(.ended(targetOffset: 1, velocity: -2))
        #expect(x(ids[1]) <= width * 0.5 + 1)
        #expect(x(ids[1]) > width * 0.2)
        // メインスレッドが塞がっていても、描画側で進む。
        let blocked = x(ids[1])
        usleep(50_000)
        CATransaction.flush()
        #expect(x(ids[1]) < blocked - 5)
        var previous = CGFloat.infinity
        while swipe.isMoving {
            #expect(x(ids[1]) <= previous + 0.5)
            #expect(x(ids[1]) > -0.5)
            #expect(abs(x(ids[1]) - x(ids[0]) - width) < 1.5)
            previous = x(ids[1])
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(previous < 2)
        #expect(pager.page(for: ids[0])?.isHidden == true)

        // 着地の途中で触れ直しても、見えている位置から続けて次へ送れる。
        store.selectSpace(ids[0])
        try await wait { swipe.isMoving }
        try await wait { abs(swipe.currentOffset) < 0.6 }
        let grabbed = swipe.currentOffset
        #expect(grabbed < 0)
        sidebar.onInteractiveSwipe?(.changed(progress: grabbed))
        #expect(pager.page(for: ids[1])?.isHidden == false)
        sidebar.onInteractiveSwipe?(.ended(targetOffset: 1))
        #expect(store.activeSpaceID == ids[1])
        #expect(abs(swipe.currentOffset - (grabbed + 1)) < 0.1)
        try await wait { !swipe.isMoving }
        #expect(!swipe.isMoving)
    }

    @MainActor
    @Test("スクロールやスペースの切り替えの後も、ドラッグ先は見えている行と一致する (#200)")
    func dropTargetMatchesVisibleRow() async throws {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let swipe = SidebarSwipeState()
        let (window, host) = makeSwipeWindow(store: store, tabs: [40, 30], swipe: swipe)
        defer { window.orderOut(nil); window.contentView = nil }
        let ids = store.spaces.map(\.id)
        let pager = try #require(findViews(of: SidebarSpacePagerNSView.self, in: host).first)
        let sidebar = try #require(findViews(of: SidebarDragHostNSView.self, in: host).first)
        let session = try #require(sidebar.dragSession)
        try await wait { pager.page(for: ids[1]) != nil }

        func check(_ id: UUID) throws {
            host.layoutSubtreeIfNeeded()
            let page = try #require(pager.page(for: id))
            // 先頭はストックの行。
            let rows = findViews(of: SidebarItemInteractionNSView.self, in: page)
                .sorted { $0.convert(NSPoint.zero, to: page).y < $1.convert(NSPoint.zero, to: page).y }
            for index in [0, 7, 12] {
                let row = rows[index + 1]
                let center = sidebar.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), from: row)
                #expect(session.resolveTabDropTarget(at: center, store: store).target == .today(index: index))
            }
        }
        try check(ids[0])
        let scrollView = try #require(sidebar.findSidebarScrollView())
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        try check(ids[0])
        store.selectSpace(ids[1])
        try await wait { store.activeSpaceID == swipe.activeID && !swipe.isMoving }
        try check(ids[1])
    }

    @MainActor
    @Test("背景色は指の位置に応じて混ざり、離しても選択が変わっても途切れない (#200)")
    func spaceThemeFollowsSwipe() throws {
        let (first, second) = (UUID(), UUID())
        func stops(_ red: Double) -> SpaceThemeStops {
            let color = RGBAColor(red: red, green: 0, blue: 0)
            return SpaceThemeStops(primary: color, secondary: color, opacity: 1)
        }
        let themes = [first: stops(0), second: stops(1)]
        let view = SpaceThemeGradientNSView(activeID: first, themes: themes)
        view.followSwipe(progress: -0.4, toward: second)
        #expect(abs(view.shown.primary.red - 0.4) < 0.001)
        let motion = SidebarSwipeMotion(start: 0.6, velocity: 0, response: 0.22)
        view.landSwipe(on: second, motion: motion)
        let landing = try #require(view.layer?.animation(forKey: "colors") as? CASpringAnimation)
        let from = try #require((landing.fromValue as? [CGColor])?.first?.components)
        #expect(abs(from[0] - 0.4) < 0.001)
        view.update(activeID: second, themes: themes, animated: true)
        #expect(view.layer?.animation(forKey: "colors") is CASpringAnimation)
        view.restSwipe(on: second)
        #expect(view.shown == stops(1))
    }

    @Test("着地は離した時の速さから始まり、行き過ぎない。弾いた向きと触れ直した位置も反映する (#200)")
    func swipeMotionCarriesVelocity() {
        let motion = SidebarSwipeMotion(start: 0.5, velocity: -4, response: 0.22, began: 100)
        #expect(motion.offset(at: 100) == 0.5)
        #expect(abs((motion.offset(at: 100.001) - 0.5) / 0.001 + 4) < 0.3)
        for velocity in [CGFloat(0), -4, -100] {
            let motion = SidebarSwipeMotion(start: 0.5, velocity: velocity, response: 0.22, began: 0)
            let offsets = (0...120).map { motion.offset(at: Double($0) / 120) }
            #expect(offsets.allSatisfy { $0 >= 0 && $0 <= 0.5 })
            #expect(offsets.last == 0)
        }

        func release(_ deltas: [CGFloat], from progress: CGFloat = 0, pause: TimeInterval = 0.008) -> SidebarSpaceSwipeEvent? {
            var tracker = SidebarSpaceSwipeTracker()
            var time = 10.0
            func send(_ deltaX: CGFloat, _ phase: NSEvent.Phase) -> SidebarSpaceSwipeEvent? {
                tracker.consumeInteractive(
                    deltaX: deltaX, deltaY: 0, phase: phase, momentumPhase: [], hasPreciseDeltas: true,
                    canSwipePrev: true, canSwipeNext: true, pageWidth: 200, timestamp: time, currentProgress: { progress }
                ).event
            }
            for (index, delta) in deltas.enumerated() {
                _ = send(delta, index == 0 ? .began : .changed)
                time += 0.008
            }
            time += pause
            return send(0, .ended)
        }
        func target(_ event: SidebarSpaceSwipeEvent?) -> Int? {
            if case .ended(let offset, _) = event { return offset }
            return nil
        }
        #expect(target(release([-8, -8, -8])) == 1)
        #expect(target(release([-8, -8, -8], pause: 0.2)) == 0)
        // 前のスペースが半分見えている間に次へ弾いたら、次へ進む。
        #expect(target(release([-8, -8, -8], from: 0.5)) == 1)
    }

    @MainActor
    @Test("履歴開閉中はタブごとに最後のタイトルだけ反映し、遷移先には持ち越さない")
    func historyDrawerDefersTitles() async {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = BrowserTab(title: "元", urlString: "https://one.example/")
        let second = BrowserTab(title: "別", urlString: "https://two.example/")
        store.spaces[0].tabs = [first, second]
        store.history.record(title: "元", urlString: "https://one.example/")
        store.toggleLibraryDrawer(section: .history)
        let revision = store.history.revision
        store.updateTabMetadata(tabID: first.id, title: "途中", urlString: nil)
        store.updateTabMetadata(tabID: first.id, title: "確定", urlString: nil)
        store.updateTabMetadata(tabID: second.id, title: "古い", urlString: nil)
        #expect(store.tab(withID: first.id)?.title == "元")
        #expect(store.history.revision == revision)
        store.updateTabMetadata(tabID: second.id, title: nil, urlString: "https://next.example/")
        #expect(store.tab(withID: second.id)?.urlString == "https://next.example/")
        await store.drawerTitleTask?.value
        #expect(store.tab(withID: first.id)?.title == "確定")
        #expect(store.tab(withID: second.id)?.title == "別")
        #expect(store.history.entries.map(\.title) == ["https://next.example/", "確定"])
        store.toggleHistoryDrawer()
        store.updateTabMetadata(tabID: first.id, title: "閉じる", urlString: nil)
        #expect(store.tab(withID: first.id)?.title == "確定")
        await store.drawerTitleTask?.value
        #expect(store.tab(withID: first.id)?.title == "閉じる")
        store.toggleLibraryDrawer(section: .downloads)
        store.updateTabMetadata(tabID: first.id, title: "即時", urlString: nil)
        #expect(store.tab(withID: first.id)?.title == "即時")
    }

    @MainActor
    @Test("⌘Y の履歴パネルは幅760ptで開き、背後のタブ一覧を作り直さずに閉じる")
    func historyDrawerPresentation() async throws {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.isCommandBarPresented = false
        store.isSidebarVisible = true
        store.history.entries = (0..<2000).map {
            HistoryEntry(title: "履歴 \($0)", urlString: "https://example.test/\($0)")
        }
        store.history.revision += 1
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: MainWindowView(store: store))
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        let sidebar = try #require(findViews(of: SidebarDragHostNSView.self, in: host).first)
        func drawer() -> LibraryDrawerSwipeHostNSView? {
            host.layoutSubtreeIfNeeded()
            return findViews(of: LibraryDrawerSwipeHostNSView.self, in: host).first
        }
        let originalResponder = window.firstResponder
        // 一度も開いていない状態で準備され、現在のセクションや入力先を奪わない。
        let ready = ContinuousClock.now + .seconds(3)
        while drawer() == nil && ContinuousClock.now < ready {
            try await Task.sleep(for: .milliseconds(16))
        }
        let panel = try #require(drawer())
        #expect(!store.isHistoryDrawerPresented)
        #expect(window.firstResponder === originalResponder)
        #expect(store.activeLibrarySection == .spaces)
        #expect(panel.bounds.width == 760)
        #expect(panel.convert(panel.bounds, to: host).maxX <= 0.5)
        #expect(panel.isSuspendedProvider?() == true)
        // インデックスを差分更新できる場合は、次の準備まで待たず同じパネルを利用する。
        store.history.record(title: "追加", urlString: "https://new.example/")
        try await Task.sleep(for: .milliseconds(100))
        #expect(drawer() === panel)
        #expect(store.history.timelineCaches[.history]?.key.revision == store.history.revision)
        store.history.record(title: "確定タイトル", urlString: "https://new.example/")
        try await Task.sleep(for: .milliseconds(100))
        #expect(drawer() === panel)
        #expect(store.history.timelineCaches[.history]?.key.revision == store.history.revision)
        store.openHistoryDrawer(initialQuery: "履歴 20")
        let opened = ContinuousClock.now + .seconds(3)
        while abs(panel.convert(panel.bounds, to: host).maxX - 760) >= 0.5 && ContinuousClock.now < opened {
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
        }
        #expect(drawer() === panel)
        #expect(store.activeLibrarySection == .history)
        #expect(store.pendingHistorySearchQuery == nil)
        #expect(panel.isSuspendedProvider?() == false)
        #expect(abs(panel.convert(panel.bounds, to: host).maxX - 760) < 0.5)
        #expect(findViews(of: SidebarDragHostNSView.self, in: host).first === sidebar)
        store.toggleHistoryDrawer()
        // 500ms の準備待ちより短い間隔でタイトル変更が続いても次のパネルが用意される。
        let deadline = ContinuousClock.now + .seconds(3)
        var revision = 0
        repeat {
            store.history.record(title: "連続更新 \(revision)", urlString: "https://new.example/")
            revision += 1
            try await Task.sleep(for: .milliseconds(100))
            if let next = drawer(), next !== panel { break }
        } while ContinuousClock.now < deadline
        let next = try #require(drawer())
        #expect(next !== panel)
        #expect(next.convert(next.bounds, to: host).maxX <= 0.5)
        #expect(store.history.timelineCaches[.history]?.key.revision == store.history.revision)
        store.applySystemPowerProfile(.init(powerSource: .battery, isLowPowerMode: true, thermalState: .nominal))
        try await Task.sleep(for: .milliseconds(800))
        #expect(drawer() == nil)
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal))
        let restored = ContinuousClock.now + .seconds(3)
        while drawer() == nil && ContinuousClock.now < restored {
            try await Task.sleep(for: .milliseconds(16))
        }
        try #require(drawer() != nil)
        store.handleMemoryPressure(level: .warning)
        try await Task.sleep(for: .milliseconds(650))
        #expect(drawer() == nil)
        #expect(findViews(of: SidebarDragHostNSView.self, in: host).first === sidebar)
    }

    @MainActor
    @Test("履歴パネルは画面の外から滑り込み、アプリが忙しくても止まらず、触れ直しても位置が飛ばない (#200)")
    func historyDrawerSlides() async throws {
        let (store, directory) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.isCommandBarPresented = false
        store.isSidebarVisible = true
        store.history.entries = (0..<200).map { HistoryEntry(title: "履歴 \($0)", urlString: "https://example.test/\($0)") }
        store.history.revision += 1
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: MainWindowView(store: store))
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        window.orderFront(nil)
        func drawer() -> LibraryDrawerSwipeHostNSView? {
            findViews(of: LibraryDrawerSwipeHostNSView.self, in: host).first
        }
        func edge() throws -> CGFloat {
            CATransaction.flush()
            let root = try #require(host.layer?.presentation())
            let stage = try #require(findViews(of: LibraryDrawerStageNSView.self, in: host).first)
            let panel = try #require(stage.subviews.last?.layer?.presentation())
            return panel.convert(CGPoint(x: LibraryDrawerAnimation.width(of: store.activeLibrarySection), y: 0), to: root).x
        }
        func wait(until done: () throws -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while try !done() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
            #expect(try done())
        }
        try await wait { drawer() != nil }
        let panel = try #require(drawer())
        let sidebar = try #require(findViews(of: SidebarDragHostNSView.self, in: host).first)
        let stage = try #require(findViews(of: LibraryDrawerStageNSView.self, in: host).first)
        #expect(stage.hitTest(NSPoint(x: 100, y: 300)) == nil)

        // ⌘Y: 開き始めた直後から、メインスレッドを塞いでも進む。
        // 経過時間はマシンの負荷で変わるので、決まった距離ではなく、同じ時刻の曲線の位置と比べる。
        func expectOnCurve() throws {
            let before = 760 + panel.swipeOrigin() * 792
            let shown = try edge()
            let after = 760 + panel.swipeOrigin() * 792
            #expect(shown > before - 3 && shown < after + 3, "画面 \(shown)、曲線 \(before)〜\(after)")
        }
        store.toggleHistoryDrawer()
        try expectOnCurve()
        usleep(150_000)
        try expectOnCurve()
        try await wait { try abs(edge() - 760) < 0.5 }
        #expect(drawer() === panel)

        // 指で閉じかけて戻す。端は指と同じ距離だけ動き、離しても飛ばない。
        panel.onInteractiveSwipe?(.changed(progress: -0.25))
        #expect(try abs(edge() - (760 - 0.25 * 792)) < 1)
        #expect(abs(panel.swipeOrigin() + 0.25) < 0.01)
        panel.onInteractiveSwipe?(.ended(targetOffset: 0))
        #expect(try edge() >= 760 - 0.25 * 792 - 1)
        #expect(store.isHistoryDrawerPresented)
        try await wait { try abs(edge() - 760) < 0.5 }

        // 弾いて閉じる途中で、左端のスペースから引き直す。
        panel.onInteractiveSwipe?(.changed(progress: -0.2))
        panel.onInteractiveSwipe?(.ended(targetOffset: 1, velocity: -2))
        #expect(!store.isHistoryDrawerPresented)
        #expect(stage.hitTest(NSPoint(x: 100, y: 300)) == nil)
        // 待つと負荷次第で閉じ切ってしまうので、すぐに掴む。
        let origin = sidebar.swipeOrigin()
        #expect(origin > 0)
        sidebar.onInteractiveSwipe?(.changed(progress: origin))
        let expected = origin * store.sidebarWidth - 32
        #expect(try abs(edge() - expected) < 2)
        #expect(drawer() === panel)
        sidebar.onInteractiveSwipe?(.ended(targetOffset: -1, velocity: 1))
        #expect(store.isHistoryDrawerPresented)
        try await wait { try abs(edge() - 760) < 0.5 }

        // 引き出しを取りやめると、パネルごと片付く。
        store.toggleHistoryDrawer()
        try await wait { drawer() !== panel }
        sidebar.onInteractiveSwipe?(.changed(progress: 0.5))
        #expect(!store.isHistoryDrawerPresented)
        sidebar.onInteractiveSwipe?(.cancelled)
        #expect(!store.isHistoryDrawerPresented)

        // 用意していない幅の違う画面も、同じように開く。外側を押すと閉じる。
        store.toggleLibraryDrawer(section: .downloads)
        try await wait { try drawer() != nil && abs(edge() - 460) < 0.5 }
        let current = try #require(findViews(of: LibraryDrawerStageNSView.self, in: host).first)
        #expect(current.hitTest(NSPoint(x: 100, y: 300)) != nil)
        #expect(current.hitTest(NSPoint(x: 600, y: 300)) === current.subviews.first)
        #expect(drawer()?.bounds.width == 460)
    }

    @MainActor
    private func configureGeometry(on session: SidebarDragSession) {
        session.gridColumns = 2
        session.gridSpacing = 7
        session.gridTileSize = CGSize(width: 98, height: 48)
        session.gridSectionFrame = CGRect(x: 8, y: 80, width: 204, height: 48)

        session.pinnedHeaderFrame = CGRect(x: 8, y: 136, width: 204, height: 24)
        session.pinnedTopTabsFrame = CGRect(x: 8, y: 164, width: 204, height: 108)
        session.pinnedSectionFrame = CGRect(x: 8, y: 164, width: 204, height: 148)

        session.todayDividerFrame = CGRect(x: 8, y: 320, width: 204, height: 12)
        session.todaySectionFrame = CGRect(x: 8, y: 368, width: 204, height: 140)

        session.rowWidth = 204
        session.rowHeight = 32
        session.rowSpacing = 4
    }

    @MainActor
    @Test("CommandBar is centered over full window and never blocks first click on sidebar tabs outside the card")
    func commandBarCenteredOverWindowAndDoesNotBlockSidebarTabClick() async throws {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab1 = store.openTab(url: URL(string: "https://example.com")!, activate: false, isPinned: true)
        let tab2 = store.openTab(url: URL(string: "https://swift.org")!, activate: false, isPinned: false)
        store.presentCommandBar(mode: .newTab)

        let window = UnconstrainedTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: MainWindowView(store: store))
        hostingView.frame = NSRect(x: 0, y: 0, width: 1280, height: 640)
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 1280, height: 640))
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        hostingView.layoutSubtreeIfNeeded()

        // Verify CommandBar card is centered across the full window (including sidebar).
        func findAnchorViews(in root: NSView) -> [NSView] {
            var result: [NSView] = []
            if String(describing: type(of: root)).contains("OutsideClickAnchorNSView") {
                result.append(root)
            }
            for sub in root.subviews {
                result.append(contentsOf: findAnchorViews(in: sub))
            }
            return result
        }
        let anchorView = try #require(findAnchorViews(in: hostingView).first)
        let cardFrame = anchorView.convert(anchorView.bounds, to: nil)
        #expect(abs(cardFrame.midX - hostingView.bounds.midX) < 2.0)

        let interactionViews = findViews(of: SidebarItemInteractionNSView.self, in: hostingView)
        #expect(!interactionViews.isEmpty)

        // Every tab row interaction view should cover the full padded row height (>= 28pt)
        let tabRowViews = interactionViews.filter { $0.convert($0.bounds, to: nil).width > 150 }
        #expect(!tabRowViews.isEmpty)
        for rowView in tabRowViews {
            let rect = rowView.convert(rowView.bounds, to: nil)
            #expect(rect.height >= 28.0)
            let samplePoints = [
                NSPoint(x: rect.midX, y: rect.midY),
                NSPoint(x: rect.minX + 3, y: rect.midY),
                NSPoint(x: rect.maxX - 3, y: rect.midY),
                NSPoint(x: rect.midX, y: rect.minY + 3),
                NSPoint(x: rect.midX, y: rect.maxY - 3)
            ]
            for pt in samplePoints {
                let hit = hostingView.hitTest(pt)
                #expect(hit === rowView)
            }
        }

        // Click the right edge of a tab row while CommandBar is presented
        let target = try #require(tabRowViews.last)
        let rect = target.convert(target.bounds, to: nil)
        let clickPoint = NSPoint(x: rect.maxX - 10, y: rect.minY + 4)

        let downEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 10,
            clickCount: 1,
            pressure: 1.0
        ))
        let upEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.04,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 11,
            clickCount: 1,
            pressure: 0.0
        ))

        let feedback = try #require(target.feedback)
        let before = feedback.releaseCount
        NSApp.sendEvent(downEvent)
        #expect(feedback.contact != nil)
        try? await Task.sleep(for: .milliseconds(30))
        NSApp.sendEvent(upEvent)
        #expect(feedback.contact == nil)
        #expect(feedback.releaseCount == before + 1)
        try? await Task.sleep(for: .milliseconds(80))

        #expect(store.isCommandBarPresented == false)
        #expect(store.activeTab != nil)
        _ = (tab1, tab2)
    }

    @MainActor
    @Test("Dragging a Flow or Stock tab live-displaces sibling tabs before drop and cancels cleanly on Escape")
    func liveTabDisplacementBeforeDropAndCancel() {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Clear seeded today tabs so our order is deterministic: [t1, t2, t3]
        store.clearTodayTabs()
        let t3 = store.openTab(url: URL(string: "https://three.example")!, activate: false)
        let t2 = store.openTab(url: URL(string: "https://two.example")!, activate: false)
        let t1 = store.openTab(url: URL(string: "https://one.example")!, activate: false)
        #expect(store.activeSpace.todayTabs.map(\.id) == [t1.id, t2.id, t3.id])

        let session = SidebarDragSession()
        configureGeometry(on: session)

        let visual = DraggedTabVisual(
            tabID: t1.id,
            title: t1.displayTitle,
            host: "one.example",
            iconURL: nil,
            count: 1,
            isDarkBackground: true,
            startedAsTile: false
        )
        session.beginTabDrag(
            ids: [t1.id],
            visual: visual,
            store: store,
            itemFrameInSidebar: CGRect(x: 8, y: 368, width: 204, height: 32),
            cursorInSidebar: CGPoint(x: 100, y: 384),
            installMonitors: false
        )

        #expect(session.previewTarget == .today(index: 0))
        #expect(session.isHoveringGrid == false)

        // Move down into slot 1 (y = 368 + 36 + 16 = 420): t2 is displaced upward before dropping!
        session.updateDrag(at: CGPoint(x: 100, y: 420), store: store)
        #expect(session.previewTarget == .today(index: 1))
        #expect(session.projectedTodayTabs(base: store.activeSpace.todayTabs, store: store).map(\.id) == [t2.id, t1.id, t3.id])
        // Store must remain untouched while dragging
        #expect(store.activeSpace.todayTabs.map(\.id) == [t1.id, t2.id, t3.id])

        // Move further down into slot 2 (y = 368 + 72 + 16 = 456): t3 is also displaced upward
        session.updateDrag(at: CGPoint(x: 100, y: 456), store: store)
        #expect(session.previewTarget == .today(index: 2))
        #expect(session.projectedTodayTabs(base: store.activeSpace.todayTabs, store: store).map(\.id) == [t2.id, t3.id, t1.id])

        // Cancel drag restores original state without mutating store
        session.cancelDrag()
        #expect(session.isDragging == false)
        #expect(store.activeSpace.todayTabs.map(\.id) == [t1.id, t2.id, t3.id])

        // Drag again and drop at index 1
        session.beginTabDrag(
            ids: [t1.id],
            visual: visual,
            store: store,
            itemFrameInSidebar: CGRect(x: 8, y: 368, width: 204, height: 32),
            cursorInSidebar: CGPoint(x: 100, y: 384),
            installMonitors: false
        )
        session.updateDrag(at: CGPoint(x: 100, y: 420), store: store)
        let committed = session.finishDrag(store: store)
        #expect(committed == true)
        #expect(store.activeSpace.todayTabs.map(\.id) == [t2.id, t1.id, t3.id])
    }

    @MainActor
    @Test("Dragging a tab into Grid morphs to tile mode and leaving Grid morphs back to tab mode bidirectionally")
    func tabToTileMorphingAcrossGridBoundary() {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let initialFavCount = store.sharedFavorites.count
        let flowTab = store.openTab(url: URL(string: "https://morph.example")!, activate: false)

        let session = SidebarDragSession()
        configureGeometry(on: session)

        let visual = DraggedTabVisual(
            tabID: flowTab.id,
            title: "Morph",
            host: "morph.example",
            iconURL: nil,
            count: 1,
            isDarkBackground: true,
            startedAsTile: false
        )
        session.beginTabDrag(
            ids: [flowTab.id],
            visual: visual,
            store: store,
            itemFrameInSidebar: CGRect(x: 8, y: 368, width: 204, height: 32),
            cursorInSidebar: CGPoint(x: 100, y: 384),
            installMonitors: false
        )

        // Starts in Flow as a tab shape
        #expect(session.isHoveringGrid == false)
        #expect(session.projectedFavorites(base: store.sharedFavorites, store: store).count == initialFavCount)

        // Drag up into Grid (slot 0: x = 30, y = 100) -> morphs to tile shape & displaces existing Grid tiles!
        session.updateDrag(at: CGPoint(x: 30, y: 100), store: store)
        #expect(session.isHoveringGrid == true)
        #expect(session.previewTarget == .favorites(index: 0))
        let projectedInGrid = session.projectedFavorites(base: store.sharedFavorites, store: store)
        #expect(projectedInGrid.count == initialFavCount + 1)
        #expect(projectedInGrid.first?.id == flowTab.id)

        // Move across Grid to column 1 (x = 150, y = 100) -> tile slot shifts to index 1
        session.updateDrag(at: CGPoint(x: 150, y: 100), store: store)
        #expect(session.isHoveringGrid == true)
        #expect(session.previewTarget == .favorites(index: 1))

        // Drag back out of Grid into Stock (y = 180) -> morphs back to tab shape & Grid shrinks back
        session.updateDrag(at: CGPoint(x: 100, y: 180), store: store)
        #expect(session.isHoveringGrid == false)
        if case .pinned(let folderID, _) = session.previewTarget {
            #expect(folderID == nil)
        } else {
            Issue.record("Expected previewTarget in Stock after leaving Grid, got \(String(describing: session.previewTarget))")
        }
        #expect(session.projectedFavorites(base: store.sharedFavorites, store: store).count == initialFavCount)

        // Drag back into Grid and drop -> promoted to Grid tile at exact slot
        session.updateDrag(at: CGPoint(x: 30, y: 100), store: store)
        #expect(session.isHoveringGrid == true)
        #expect(session.finishDrag(store: store) == true)
        #expect(store.sharedFavorites.first?.id == flowTab.id)
    }

    @MainActor
    @Test("Hysteresis prevents slot jitter right on row boundaries")
    func slotHysteresisPreventsBoundaryJitter() {
        let pitch: CGFloat = 36
        let minY: CGFloat = 300

        // Currently at index 0; crossing boundary (336) by only 2pt (< 4pt hysteresis) stays at 0
        let stillZero = SidebarDragSession.computeListInsertionIndex(
            cursorY: minY + pitch + 2,
            sectionMinY: minY,
            rowPitch: pitch,
            itemCount: 3,
            currentIndex: 0,
            hysteresis: 4.0
        )
        #expect(stillZero == 0)

        // Crossing by 5pt (>= 4pt hysteresis) cleanly advances to index 1
        let movedToOne = SidebarDragSession.computeListInsertionIndex(
            cursorY: minY + pitch + 5,
            sectionMinY: minY,
            rowPitch: pitch,
            itemCount: 3,
            currentIndex: 0,
            hysteresis: 4.0
        )
        #expect(movedToOne == 1)

        // Moving back up: 2pt above boundary (334) stays at 1; 5pt above boundary (331) returns to 0
        let stillOne = SidebarDragSession.computeListInsertionIndex(
            cursorY: minY + pitch - 2,
            sectionMinY: minY,
            rowPitch: pitch,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 4.0
        )
        #expect(stillOne == 1)

        let backToZero = SidebarDragSession.computeListInsertionIndex(
            cursorY: minY + pitch - 5,
            sectionMinY: minY,
            rowPitch: pitch,
            itemCount: 3,
            currentIndex: 1,
            hysteresis: 4.0
        )
        #expect(backToZero == 0)
    }

    @MainActor
    @Test("End-to-end AppKit mouseDown/mouseDragged/mouseUp reorders Flow tabs and promotes tab to Grid in live MainWindowView")
    func endToEndAppKitDragInMainWindowView() async throws {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        store.clearTodayTabs()
        let t2 = store.openTab(url: URL(string: "https://second.example")!, activate: false)
        let t1 = store.openTab(url: URL(string: "https://first.example")!, activate: false)
        store.isCommandBarPresented = false
        #expect(store.activeSpace.todayTabs.map(\.id) == [t1.id, t2.id])

        let window = UnconstrainedTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: MainWindowView(store: store))
        hostingView.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 1000, height: 700))
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(120))
        hostingView.layoutSubtreeIfNeeded()

        let interactionViews = findViews(of: SidebarItemInteractionNSView.self, in: hostingView)
        // Find the bottom-most two tab rows (Flow tabs t1 above t2 in screen coordinates;
        // in AppKit bottom-left window coords, higher minY is visually higher on screen).
        let rowViews = interactionViews
            .filter { $0.convert($0.bounds, to: nil).width > 150 }
            .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        #expect(rowViews.count >= 2)

        let topFlowRow = rowViews[rowViews.count - 2]
        let bottomFlowRow = rowViews[rowViews.count - 1]
        let topRect = topFlowRow.convert(topFlowRow.bounds, to: nil)
        let bottomRect = bottomFlowRow.convert(bottomFlowRow.bounds, to: nil)

        let startPt = NSPoint(x: topRect.midX, y: topRect.midY)
        let midPt = NSPoint(x: topRect.midX, y: topRect.midY - 8)
        let endPt = NSPoint(x: bottomRect.midX, y: bottomRect.midY - 4)

        let downEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: startPt,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 100,
            clickCount: 1,
            pressure: 1.0
        ))
        let startDragEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: midPt,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 101,
            clickCount: 1,
            pressure: 1.0
        ))
        let moveEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: endPt,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 102,
            clickCount: 1,
            pressure: 1.0
        ))
        let upEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: endPt,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.08,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 103,
            clickCount: 1,
            pressure: 0.0
        ))

        // Trigger mouseDown + initial mouseDragged directly on the view, then deliver follow-up drag & mouseUp via NSApp
        let feedback = try #require(topFlowRow.feedback)
        topFlowRow.mouseDown(with: downEvent)
        #expect(feedback.contact != nil)
        topFlowRow.mouseDragged(with: startDragEvent)
        #expect(feedback.contact == nil)
        #expect(feedback.releaseCount == 0)
        try? await Task.sleep(for: .milliseconds(30))
        NSApp.sendEvent(moveEvent)
        try? await Task.sleep(for: .milliseconds(30))
        NSApp.sendEvent(upEvent)
        try? await Task.sleep(for: .milliseconds(60))

        // Flow tab t1 should now be reordered below t2!
        #expect(store.activeSpace.todayTabs.map(\.id) == [t2.id, t1.id])

        // Next, drag Flow tab t2 up onto the Grid tile area and verify it promotes into sharedFavorites!
        // Allow the preceding spring reorder animation (0.24s) and geometry callbacks to fully settle
        // on slower CI runners before sampling view coordinates.
        var tileTarget: SidebarItemInteractionNSView?
        var updatedRows: [SidebarItemInteractionNSView] = []
        for _ in 0..<20 {
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            let updatedViews = findViews(of: SidebarItemInteractionNSView.self, in: hostingView)
            let tileViews = updatedViews.filter {
                let r = $0.convert($0.bounds, to: nil)
                return r.width > 40 && r.width < 140 && r.height >= 36
            }
            updatedRows = updatedViews
                .filter { $0.convert($0.bounds, to: nil).width > 150 }
                .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
            if let foundTile = tileViews.first, updatedRows.count >= 2 {
                tileTarget = foundTile
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(350))
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        let settledViews = findViews(of: SidebarItemInteractionNSView.self, in: hostingView)
        let settledTileViews = settledViews.filter {
            let r = $0.convert($0.bounds, to: nil)
            return r.width > 40 && r.width < 140 && r.height >= 36
        }
        let settledRows = settledViews
            .filter { $0.convert($0.bounds, to: nil).width > 150 }
            .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        let resolvedTile = try #require(settledTileViews.first ?? tileTarget)
        #expect(resolvedTile.feedback != nil)
        #expect(resolvedTile.feedback !== feedback)
        let tileRect = resolvedTile.convert(resolvedTile.bounds, to: nil)
        let flowRowToPromote = try #require((settledRows.count >= 2 ? settledRows : updatedRows).dropLast().last)
        let promoteStartRect = flowRowToPromote.convert(flowRowToPromote.bounds, to: nil)

        let pDown = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: promoteStartRect.midX, y: promoteStartRect.midY),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 200,
            clickCount: 1,
            pressure: 1.0
        ))
        let pDrag1 = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: promoteStartRect.midX, y: promoteStartRect.midY + 8),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 201,
            clickCount: 1,
            pressure: 1.0
        ))
        let pDragGrid = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: tileRect.midX, y: tileRect.midY),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 202,
            clickCount: 1,
            pressure: 1.0
        ))
        let pUpGrid = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: tileRect.midX, y: tileRect.midY),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.08,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 203,
            clickCount: 1,
            pressure: 0.0
        ))

        let favCountBefore = store.sharedFavorites.count
        // Re-ensure key/active window state before Drag #2 so parallel suites creating/closing
        // test windows cannot cause AppKit to drop synthetic NSApp.sendEvent drag/up delivery.
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        flowRowToPromote.mouseDown(with: pDown)
        flowRowToPromote.mouseDragged(with: pDrag1)
        try? await Task.sleep(for: .milliseconds(80))
        NSApp.sendEvent(pDragGrid)
        try? await Task.sleep(for: .milliseconds(80))
        NSApp.sendEvent(pUpGrid)
        for _ in 0..<40 {
            if store.sharedFavorites.count == favCountBefore + 1 {
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(store.sharedFavorites.count == favCountBefore + 1)
        #expect(store.sharedFavorites.contains(where: { $0.id == t2.id }))
    }

    @MainActor
    @Test("Sidebar two-finger horizontal swipe switches adjacent Spaces once per gesture and ignores vertical/momentum scroll (#89)")
    func sidebarTwoFingerSwipeSpaceSwitching() {
        var tracker = SidebarSpaceSwipeTracker(horizontalThreshold: 40, dominanceRatio: 1.35)

        // Vertical scroll never triggers Space switch
        #expect(tracker.consume(deltaX: -5, deltaY: 60, phase: .began, momentumPhase: [], hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: -10, deltaY: 50, phase: .changed, momentumPhase: [], hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true) == nil)

        // Non-trackpad (mouse wheel without precise deltas) is ignored
        #expect(tracker.consume(deltaX: -100, deltaY: 0, phase: [], momentumPhase: [], hasPreciseDeltas: false) == nil)

        // Horizontal swipe left (scrollingDeltaX < 0) triggers +1 exactly once per gesture
        #expect(tracker.consume(deltaX: -15, deltaY: 2, phase: .began, momentumPhase: [], hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: -30, deltaY: 3, phase: .changed, momentumPhase: [], hasPreciseDeltas: true) == 1)
        // Further changed & momentum samples in same gesture must not re-trigger
        #expect(tracker.consume(deltaX: -50, deltaY: 0, phase: .changed, momentumPhase: [], hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: -80, deltaY: 0, phase: [], momentumPhase: .changed, hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true) == nil)

        // Next gesture swiping right (scrollingDeltaX > 0) triggers -1
        #expect(tracker.consume(deltaX: 25, deltaY: 1, phase: .began, momentumPhase: [], hasPreciseDeltas: true) == nil)
        #expect(tracker.consume(deltaX: 25, deltaY: 1, phase: .changed, momentumPhase: [], hasPreciseDeltas: true) == -1)

        // Verify BrowserStore.selectAdjacentSpace clamps cleanly at first/last Space
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-swipe-space-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let visible = store.activeSpaces
        #expect(visible.count >= 2)
        let firstID = visible.first!.id
        let secondID = visible[1].id
        let lastID = visible.last!.id

        store.selectSpace(firstID)
        #expect(!store.selectAdjacentSpace(offset: -1))
        #expect(store.activeSpaceID == firstID)
        #expect(store.selectAdjacentSpace(offset: 1))
        #expect(store.activeSpaceID == secondID)
        #expect(store.selectAdjacentSpace(offset: -1))
        #expect(store.activeSpaceID == firstID)

        store.selectSpace(lastID)
        #expect(!store.selectAdjacentSpace(offset: 1))
        #expect(store.activeSpaceID == lastID)
    }

    @MainActor
    @Test("ページの配色: サイト別のオン・オフと専用の色調は、全体の設定を変えない")
    func siteColorSettingsDoNotChangeGlobalSettings() {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        store.darkModeSettings = DarkModeSettings(global: DarkModeSiteConfig(activation: .on))
        _ = store.openTab(url: URL(string: "https://www.example.com/")!, activate: true)
        let host = "example.com"
        #expect(store.activeHost == host)

        store.setDarkModeEnabledForCurrentSite(false)
        #expect(store.darkModeSettings.global.isEnabled)
        #expect(!store.isPageColorAdjustedForCurrentSite)
        store.toggleDarkModeQuick()
        #expect(store.isPageColorAdjustedForCurrentSite)
        #expect(store.darkModeSettings.configuredHosts.isEmpty)

        store.setDarkModeUsesSiteTheme(true)
        store.updateDarkModeForCurrentContext { $0.brightness = 65 }
        #expect(store.darkModeSettings.global.brightness == 100)
        // 全体を編集しても、専用の色調とオン・オフを残す。
        store.setSiteOnlyDarkModeEnabled(false)
        store.updateDarkModeGlobal { $0.brightness = 90 }
        #expect(store.darkModeSettings.effectiveConfig(forHost: host).brightness == 65)
        #expect(!store.darkModeSettings.effectiveConfig(forHost: host).isEnabled)
        store.updateDarkModeGlobal { $0.brightness = 100 }
        store.setDarkModeUsesSiteTheme(false)
        #expect(store.darkModeSettings.effectiveConfig(forHost: host).brightness == 100)
        // 選び直せば、専用の値が戻る。
        store.setDarkModeUsesSiteTheme(true)
        #expect(store.darkModeSettings.effectiveConfig(forHost: host).brightness == 65)
        store.removeDarkModeSite(host)
        #expect(store.darkModeSettings.configuredHosts.isEmpty)

        // サイトだけオフにしたあと共通に戻すと、オン・オフも全体に揃う。
        store.setDarkModeEnabledForCurrentSite(false)
        #expect(store.darkModeSettings.hasSiteRule(forHost: host))
        store.setDarkModeUsesSiteTheme(false)
        #expect(!store.darkModeSettings.hasSiteRule(forHost: host))
        #expect(store.isPageColorAdjustedForCurrentSite)

        // 共通に戻して捨てた色調は、スイッチを操作しただけでは復活しない。
        store.setDarkModeUsesSiteTheme(true)
        store.updateDarkModeForCurrentSite { $0.brightness = 60 }
        store.setDarkModeUsesSiteTheme(false)
        store.setDarkModeEnabledForCurrentSite(false)
        store.setSiteOnlyDarkModeEnabled(true)
        #expect(store.isPageColorAdjustedForCurrentSite)
        #expect(store.darkModeSettings.hasSiteRule(forHost: host))
        #expect(store.darkModeSettings.effectiveConfig(forHost: host).brightness == store.darkModeSettings.global.brightness)
    }

    @MainActor
    @Test("カスタム CSS: 値はすぐ残り、ページへの反映は入力が止まってから1回になる")
    func customCSSIsAppliedAfterTypingStops() async throws {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        store.darkModeSettings = DarkModeSettings(global: DarkModeSiteConfig(activation: .on))
        _ = store.openTab(url: URL(string: "https://www.example.com/")!, activate: true)
        store.updateCustomCSSForCurrentContext("a")
        store.updateCustomCSSForCurrentContext("ab")
        #expect(store.darkModeSettings.global.customCSS == "ab")
        let pending = try #require(store.pendingCustomCSSApply)
        await pending.value
        #expect(store.pendingCustomCSSApply == nil)

        // サイト専用のときは全体を変えない。ほかの変更で反映されたら、予約は残らない。
        store.setDarkModeUsesSiteTheme(true)
        store.updateCustomCSSForCurrentContext("site")
        #expect(store.darkModeSettings.global.customCSS == "ab")
        #expect(store.darkModeSettings.effectiveConfig(forHost: "example.com").customCSS == "site")
        store.updateCustomCSSForCurrentContext("all", sharedOnly: true)
        #expect(store.darkModeSettings.global.customCSS == "all")
        store.updateDarkModeGlobal { $0.brightness = 90 }
        #expect(store.pendingCustomCSSApply == nil)
    }

    @MainActor
    @Test("SiteControlPopoverView keeps language dropdown fixed at 26pt height after switching to taller tab and back (#142)")
    func siteControlPopoverDropdownDoesNotStretchAcrossTabSwitches() async throws {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = store.openTab(url: URL(string: "https://gemini.google.com/app")!, activate: true)
        store.siteControlActiveTab = .overview

        let hostingView = NSHostingView(rootView: SiteControlPopoverView(store: store))
        // Simulate an NSPopover that expanded for a taller tab (e.g. darkMode ~520pt) and returns to overview.
        hostingView.frame = NSRect(x: 0, y: 0, width: 396, height: 560)
        hostingView.layoutSubtreeIfNeeded()
        let initialOverviewHeight = hostingView.fittingSize.height

        store.siteControlActiveTab = .darkMode
        hostingView.rootView = SiteControlPopoverView(store: store)
        hostingView.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        hostingView.layoutSubtreeIfNeeded()

        store.siteControlActiveTab = .overview
        hostingView.rootView = SiteControlPopoverView(store: store)
        hostingView.frame = NSRect(x: 0, y: 0, width: 396, height: 560)
        hostingView.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        hostingView.layoutSubtreeIfNeeded()

        let triggers = findViews(of: PanelMenuTriggerNSView.self, in: hostingView)
        #expect(triggers.count == 1)
        let triggerHeight = try #require(triggers.first?.bounds.height)
        #expect(triggerHeight >= 24 && triggerHeight <= 28)
        #expect(abs(hostingView.fittingSize.height - initialOverviewHeight) < 2.0)
    }

    @Test("SpaceIndicatorLayout keeps constant bar width and slides active white pill monotonically across spaces (#143)")
    func spaceIndicatorLayoutSlidesPillAcrossSpaces() {
        typealias Layout = SidebarView.SpaceIndicatorLayout
        for count in [2, 3, 5] {
            let total = Layout.totalWidth(count: count)
            var previousPillX: CGFloat = -1
            for active in 0..<count {
                let pillX = Layout.pillMinX(activeIndex: active, count: count)
                #expect(pillX > previousPillX)
                #expect(pillX >= 0)
                #expect(pillX + Layout.pillWidth <= total)
                previousPillX = pillX

                // Verify every slot fits cleanly inside [0, total] without overlap
                var cursor: CGFloat = 0
                for idx in 0..<count {
                    let minX = Layout.slotMinX(at: idx, activeIndex: active, count: count)
                    #expect(abs(minX - cursor) < 0.001)
                    cursor = minX + Layout.slotWidth(at: idx, activeIndex: active) + Layout.slotSpacing
                }
                #expect(abs((cursor - Layout.slotSpacing) - total) < 0.001)
            }
        }
    }

    @Test("インタラクティブスワイプは進捗・ラバーバンド・確定閾値・インジケーター補間を連続計算する (#159)")
    func interactiveSwipeAndIndicatorInterpolation() {
        var tracker = SidebarSpaceSwipeTracker()

        // 縦スクロールは縦ロックされ、横スワイプイベントを発火しない
        let v1 = tracker.consumeInteractive(deltaX: -2, deltaY: 18, phase: .began, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: true, pageWidth: 200)
        #expect(v1.event == nil && !v1.shouldConsumeEvent)
        let v2 = tracker.consumeInteractive(deltaX: -40, deltaY: 10, phase: .changed, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: true, pageWidth: 200)
        #expect(v2.event == nil && !v2.shouldConsumeEvent)
        _ = tracker.consumeInteractive(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: true, pageWidth: 200)

        // 横スワイプ（次スペース方向へ 40% = -80pt / 200pt）→ リアルタイム progress 出力 & 離すと +1 確定
        let h1 = tracker.consumeInteractive(deltaX: -20, deltaY: 1, phase: .began, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 200)
        #expect(h1.shouldConsumeEvent)
        #expect(h1.event == .changed(progress: -0.1))
        let h2 = tracker.consumeInteractive(deltaX: -60, deltaY: 0, phase: .changed, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 200)
        #expect(h2.shouldConsumeEvent)
        #expect(h2.event == .changed(progress: -0.4))
        let hEnd = tracker.consumeInteractive(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 200)
        #expect(hEnd.event == .ended(targetOffset: 1))

        // 端のラバーバンド減衰（canSwipePrev = false で右方向へ大きく引いても 0.22 未満に抑えられる）
        let rubber = SidebarSpaceSwipeTracker.clampedProgress(raw: 0.9, canSwipePrev: false, canSwipeNext: true)
        #expect(rubber > 0 && rubber < 0.22)

        // 下部インジケーターの連続補間（0 → 1 の中間 0.5 でピル座標がちょうど中間に来る）
        typealias Layout = SidebarView.SpaceIndicatorLayout
        let x0 = Layout.pillMinX(activeIndex: 0, count: 3)
        let x1 = Layout.pillMinX(activeIndex: 1, count: 3)
        let xMid = Layout.interpolatedPillMinX(continuousActiveIndex: 0.5, count: 3)
        #expect(abs(xMid - (x0 + x1) * 0.5) < 0.001)
        #expect(abs(Layout.interpolatedDotOpacity(at: 0, continuousActiveIndex: 0.5) - 0.5) < 0.001)
        #expect(abs(Layout.interpolatedDotOpacity(at: 1, continuousActiveIndex: 0.5) - 0.5) < 0.001)
        #expect(Layout.interpolatedDotOpacity(at: 2, continuousActiveIndex: 0.5) == 1.0)
    }

    @MainActor @Test("横スワイプ状態マシンは縦スクロール中にisHorizontalActiveを立てず、左端右スワイプとドロワー左スワイプ閉じを判定できる")
    func drawerSwipeAndHorizontalActiveGuard() {
        var tracker = HorizontalTrackpadSwipeTracker(horizontalThreshold: 36, dominanceRatio: 1.4, commitProgressThreshold: 0.22)
        // 縦スクロールでは水平ロックされない
        _ = tracker.consumeInteractive(deltaX: 1, deltaY: 20, phase: .began, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: false, pageWidth: 200)
        #expect(!tracker.isHorizontalActive)
        _ = tracker.consumeInteractive(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: false, pageWidth: 200)

        // 左端スペースから右スワイプ（履歴引き出し方向: deltaX > 0）→ 確定 -1
        let pull1 = tracker.consumeInteractive(deltaX: 30, deltaY: 0, phase: .began, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: false, pageWidth: 200)
        #expect(tracker.isHorizontalActive)
        #expect(pull1.shouldConsumeEvent)
        _ = tracker.consumeInteractive(deltaX: 40, deltaY: 0, phase: .changed, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: false, pageWidth: 200)
        let pullEnd = tracker.consumeInteractive(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: true, canSwipeNext: false, pageWidth: 200)
        #expect(pullEnd.event == .ended(targetOffset: -1))
        #expect(!tracker.isHorizontalActive)

        // 履歴ドロワー上で左スワイプ（閉じ方向: deltaX < 0）→ 確定 +1
        _ = tracker.consumeInteractive(deltaX: -30, deltaY: 0, phase: .began, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 260)
        #expect(tracker.isHorizontalActive)
        _ = tracker.consumeInteractive(deltaX: -50, deltaY: 0, phase: .changed, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 260)
        let dismissEnd = tracker.consumeInteractive(deltaX: 0, deltaY: 0, phase: .ended, momentumPhase: [], hasPreciseDeltas: true, canSwipePrev: false, canSwipeNext: true, pageWidth: 260)
        #expect(dismissEnd.event == .ended(targetOffset: 1))

        // 引き出すパネルはサイドバーより広いので、その分だけ追従を続ける。
        #expect(HorizontalTrackpadSwipeTracker.clampedProgress(raw: 2, canSwipePrev: true, canSwipeNext: false) == 1)
        #expect(HorizontalTrackpadSwipeTracker.clampedProgress(raw: 2, canSwipePrev: true, canSwipeNext: false, prevLimit: 3) == 2)
    }
}

extension SidebarInteractionTests {
    @MainActor @Test("長い選択メニューはライト・ダークの両方で高さを制限し末尾も選べる")
    func longMenuSelection() throws {
        let (store, dir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var chosen = -1
        let options: [ThemedContextMenuEntry] = (0..<100).map { i in
            .item(String(repeating: "長いスペース名", count: 6), shortcutHint: "1,234") { chosen = i }
        }
        for dark in [true, false] {
            let theme = ThemedContextMenuTheme(isDark: dark, primaryColor: store.activeSpace.primaryColor,
                                               secondaryColor: store.activeSpace.secondaryColor)
            let vm = ThemedContextMenuViewModel(entries: options, theme: theme, minWidth: 228, maxWidth: 300,
                                               onTriggerAction: { $0() }, onHoverSubmenu: { _, _, _ in },
                                               onHoverNonSubmenu: {})
            let host = NSHostingView(rootView: ThemedContextMenuView(viewModel: vm, heightLimit: 310))
            #expect(host.fittingSize.height == 310)
            #expect(host.fittingSize.width == 300)
            vm.moveHighlight(by: -1)
            #expect(vm.activateHighlighted())
            #expect(chosen == 99)
            vm.moveHighlight(by: 1)
            #expect(vm.activateHighlighted())
            #expect(chosen == 0)
        }
    }
}

extension SidebarInteractionTests {
    @MainActor @Test("履歴フィルターのクリック、矢印選択、確定、Escの順で入力を確認")
    func historyFilterInput() async throws {
        let (store, dir) = makeTestStore()
        let window = NSWindow(contentRect: CGRect(x: 40, y: 120, width: 320, height: 90),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let presenter = ThemedContextMenuPresenter.shared
        defer {
            presenter.dismiss()
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        var selected = HistorySpaceFilter.all
        let host = NSHostingView(rootView: HistorySpaceFilterView(
            store: store, filter: Binding(get: { selected }, set: { selected = $0 }),
            counts: [.all: 1], hasDeleted: true
        ))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        let trigger = try #require(findViews(of: PanelMenuTriggerNSView.self, in: host).first)
        let rect = trigger.convert(trigger.bounds, to: nil)
        func click() throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: kind, location: NSPoint(x: rect.midX, y: rect.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 10, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0))
                NSApp.sendEvent(event)
            }
        }
        func key(_ code: UInt16, _ chars: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }
        try click()
        try await Task.sleep(for: .milliseconds(50))
        try #require(presenter.isPresented)
        try key(53, "\u{1b}")
        #expect(!presenter.isPresented)
        #expect(selected == .all)
        try click()
        try await Task.sleep(for: .milliseconds(50))
        try #require(presenter.isPresented)
        try key(125, "\u{f701}")
        try key(125, "\u{f701}")
        try key(36, "\r")
        #expect(!presenter.isPresented)
        #expect(selected == .space(store.activeSpaces[0].id))
    }
}
