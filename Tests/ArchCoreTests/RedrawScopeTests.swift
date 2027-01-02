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
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            #expect(!slides(in: root).subtracting(before).isEmpty == animates)
            try await Task.sleep(for: .milliseconds(700))
            // SwiftUI に動かさせていた時は、1 つ閉じるだけで 80 回を超えた。
            #expect(window.passes <= 15)
        }
    }
}
