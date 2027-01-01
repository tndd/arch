import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@preconcurrency import WebKit
@testable import ArchCore

@Suite("SplitRestoreCleanup", .serialized)
@MainActor
struct SplitRestoreCleanupTests {
    private func makeStore() -> BrowserStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arch-split-\(UUID().uuidString)")
        return BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    }

    private func wait(_ seconds: Double = 8, until done: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while await !done() && Date() < deadline { try? await Task.sleep(for: .milliseconds(40)) }
    }

    private let blank = URL(string: "about:blank")!

    // MARK: 分割表示

    @Test("分割した 2 つのタブは両方とも動き、組の外へ移ると両方休み、戻るとまた並ぶ")
    func splitKeepsBothTabsAwake() {
        let store = makeStore()
        let other = store.openTab(url: blank).id, right = store.openTab(url: blank).id, left = store.openTab(url: blank).id
        defer { [other, right, left].forEach { store.unloadWebView(for: $0) } }
        store.ensureActiveTabLoaded()
        store.openSplit(with: right)
        #expect(store.visibleTabIDs == [left, right])
        #expect(store.isTabLoaded(right) && !store.tabActivity[right].isSilentlyBackgrounded)

        store.selectTab(right)
        #expect(store.activeSplit?.leadingID == left)
        #expect(!store.tabActivity[left].isSilentlyBackgrounded)
        #expect(store.sleepAllBackgroundTabs() == 0)

        store.selectTab(other)
        #expect(store.activeSplit == nil)
        #expect(store.tabActivity[left].isSilentlyBackgrounded && store.tabActivity[right].isSilentlyBackgrounded)

        store.selectTab(left)
        #expect(store.visibleTabIDs == [left, right])
        #expect(!store.tabActivity[left].isSilentlyBackgrounded && !store.tabActivity[right].isSilentlyBackgrounded)

        store.closeSplit()
        #expect(store.visibleTabIDs == [left])
        #expect(store.tabActivity[right].isSilentlyBackgrounded)
    }

    @Test("片側を閉じると、もう片側が残る")
    func closingOnePaneKeepsTheOther() {
        let store = makeStore()
        let right = store.openTab(url: blank).id, left = store.openTab(url: blank).id
        defer { [right, left].forEach { store.unloadWebView(for: $0) } }
        store.openSplit(with: right)
        store.closeActiveTab()
        #expect(store.activeTab?.id == right)
        #expect(store.activeSplit == nil && store.activeSpace.split == nil)

        let favorite = store.sharedFavorites[0].id
        store.openSplit(with: favorite)
        store.selectTab(favorite)
        store.closeActiveTab()
        #expect(store.activeTab?.id == right)
        #expect(store.activeSpace.split == nil)
        store.unloadWebView(for: favorite)
    }

    @Test("幅の割合は範囲に収め、組とともに保存する")
    func splitRatioPersists() throws {
        let store = makeStore()
        let right = store.openTab(url: blank).id
        store.openTab(url: blank)
        store.openSplit(with: right)
        defer { store.unloadWebView(for: right) }
        store.setSplitRatio(0.95)
        #expect(store.activeSplit?.ratio == 0.8)
        let data = try JSONEncoder().encode(store.activeSpace)
        #expect(try JSONDecoder().decode(Space.self, from: data).split == store.activeSplit)
    }

    @Test("分割の両側が、それぞれの幅で同じ窓に載る")
    func bothPanesAreAttached() async throws {
        let store = makeStore()
        let right = store.openTab(url: blank).id, left = store.openTab(url: blank).id
        defer { [right, left].forEach { store.unloadWebView(for: $0) } }
        store.isCommandBarPresented = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindowView(store: store))
        window.orderBack(nil)
        defer { window.close() }
        await wait { store.managedTabs[left]?.webView.window === window }
        store.openSplit(with: right)
        store.setSplitRatio(0.6)
        await wait {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let a = store.managedTabs[left]?.webView, let b = store.managedTabs[right]?.webView else { return false }
            return a.window === window && b.window === window && abs(a.frame.width / (a.frame.width + b.frame.width) - 0.6) < 0.02
        }
        let a = try #require(store.managedTabs[left]?.webView), b = try #require(store.managedTabs[right]?.webView)
        #expect(a.window === window && b.window === window && !a.isHidden && !b.isHidden)
        #expect(abs(a.frame.width / (a.frame.width + b.frame.width) - 0.6) < 0.02)
        #expect(a.convert(a.bounds, to: nil).maxX <= b.convert(b.bounds, to: nil).minX)

        store.selectTab(right)
        store.closeSplit()
        await wait { b.superview != nil && b.frame.width > 800 && a.isHiddenOrHasHiddenAncestor || a.window == nil }
        #expect(b.window === window && !b.isHidden)
    }

    // MARK: 休止からの復元

    @Test("休止したタブは、戻る履歴とスクロール位置ごと開き直す")
    func sleptTabRestoresHistoryAndScroll() async throws {
        let server = try await PageServer.start()
        defer { server.stop() }
        let store = makeStore()
        let tab = store.openTab(url: server.url("/one"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        func attach() throws -> ManagedWebTab {
            let managed = store.ensureManagedTab(for: try #require(store.tab(withID: tab.id)), in: store.activeSpace)
            managed.webView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            window.contentView?.addSubview(managed.webView)
            return managed
        }
        var managed = try attach()
        await wait { managed.webView.url?.path == "/one" && !managed.webView.isLoading }
        managed.load(url: server.url("/two"))
        await wait { managed.webView.url?.path == "/two" && !managed.webView.isLoading }
        await wait { store.tab(withID: tab.id)?.urlString == server.url("/two").absoluteString }
        _ = try await managed.evaluateJSInPageWorld("window.scrollTo(0, 900); 'ok'")
        try await Task.sleep(for: .milliseconds(700))

        store.unloadWebView(for: tab.id, reason: "idleSleep")
        managed = try attach()
        await wait { managed.webView.url?.path == "/two" && !managed.webView.isLoading }
        #expect(managed.webView.canGoBack)
        await wait { (try? await managed.evaluateJSInPageWorld("String(Math.round(window.scrollY))")) == "900" }
        #expect(try await managed.evaluateJSInPageWorld("String(Math.round(window.scrollY))") == "900")

        managed.goBack()
        await wait { managed.webView.url?.path == "/one" }
        #expect(managed.webView.url?.path == "/one")
        store.unloadWebView(for: tab.id, reason: "sessionChanged")
        #expect(store.suspendedPages.take(tab.id, matching: server.url("/one").absoluteString) == nil)
    }

    @Test("保存した状態は、同じページのときだけ一度使う")
    func suspendedStateIsSingleUse() {
        var states = SuspendedPageStates()
        let id = UUID(), reopened = UUID()
        states.store(1, urlString: "https://a.example/", for: id)
        #expect(states.take(id, matching: "https://b.example/") == nil)
        #expect(states.take(id, matching: "https://a.example/") == nil)
        states.store(2, urlString: "https://a.example/", for: id)
        states.move(from: id, to: reopened)
        #expect(states.take(reopened, matching: "https://a.example/") as? Int == 2)
        for _ in 0..<100 { states.store(0, urlString: "x", for: UUID()) }
        states.store(3, urlString: "x", for: id)
        #expect(states.take(id, matching: "x") as? Int == 3)
    }

    // MARK: フローの自動整理

    @Test("使っていないフローのタブだけをアーカイブし、元に戻せる")
    func staleFlowTabsAreArchived() throws {
        let store = makeStore()
        let now = Date()
        let pinned = store.activeSpace.tabs.filter(\.isPinned).map(\.id)
        let stale = store.activeSpace.todayTabs.first!.id
        let recent = store.openTab(url: URL(string: "https://recent.example/")!, activate: false).id
        let active = store.openTab(url: URL(string: "https://active.example/")!).id
        let right = store.openTab(url: URL(string: "https://right.example/")!, activate: false).id
        store.activeSpace.split = TabSplit(leadingID: active, trailingID: right)
        for id in store.spaces.flatMap(\.tabs).map(\.id) where id != recent {
            store.touchLastAccessed(tabID: id, at: now.addingTimeInterval(-25 * 3600))
        }
        let order = store.activeSpace.tabs.map(\.id)
        let count = store.archiveStaleFlowTabs(now: now)
        #expect(count == 2)
        #expect(store.activeSpace.todayTabs.map(\.id) == [right, active, recent])
        #expect(pinned.allSatisfy { store.tab(withID: $0) != nil })
        let archived = store.history.archivedEntries
        #expect(archived.count == 2 && archived.allSatisfy { $0.isAutoArchived })

        store.performToastAction()
        #expect(store.activeSpace.tabs.map(\.id) == order)
        #expect(store.tab(withID: stale) != nil)
        #expect(store.history.entries.isEmpty)
        #expect(store.archiveStaleFlowTabs(now: now) == 0)
    }

    @Test("有効にする前の放置時間は数えず、オフなら何もしない")
    func cleanupRespectsSettings() throws {
        let store = makeStore()
        let later = Date().addingTimeInterval(48 * 3600)
        store.updatePowerSettings { $0.flowArchiveHours = 0 }
        #expect(store.archiveStaleFlowTabs(now: later) == 0)
        store.updatePowerSettings { $0.flowArchiveHours = 24 }
        #expect(store.archiveStaleFlowTabs(now: Date().addingTimeInterval(23 * 3600)) == 0)
        #expect(store.archiveStaleFlowTabs(now: later) > 0)
        // 項目のない古い設定は、読み込んだ時刻から数え始める。
        let legacy = try JSONDecoder().decode(PowerSettings.self, from: Data("{}".utf8))
        #expect(abs(legacy.flowArchiveSince.timeIntervalSinceNow) < 5 && legacy.flowArchiveHours == 24)
    }

    @Test("自動整理の記録は 30 日で消え、手でアーカイブしたものは残る")
    func autoArchiveExpires() {
        let store = makeStore()
        let now = Date(), old = now.addingTimeInterval(-31 * 86_400)
        func entry(_ name: String, auto: Bool, at date: Date) -> HistoryEntry {
            HistoryEntry(title: name, urlString: "https://\(name).example/", visitedAt: date, isArchived: true, archivedAt: date, isAutoArchived: auto)
        }
        store.history.entries = [entry("manual", auto: false, at: old), entry("auto", auto: true, at: old)]
        store.history.addAutoArchived([entry("new", auto: true, at: now)], now: now)
        #expect(store.history.entries.map(\.title) == ["new", "manual"])
    }
}

/// 縦に長いページを返すローカルサーバー。
private final class PageServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.arch.pages")

    private init() throws { listener = try NWListener(using: .tcp, on: .any) }

    static func start() async throws -> PageServer {
        let server = try PageServer()
        server.listener.newConnectionHandler = { [queue = server.queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = "<!doctype html><title>p</title><body style='margin:0'><div style='height:5000px'>x</div>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            server.listener.stateUpdateHandler = { [weak listener = server.listener] state in
                if case .ready = state {
                    listener?.stateUpdateHandler = nil
                    continuation.resume()
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)\(path)")! }
    func stop() { listener.cancel() }
}
