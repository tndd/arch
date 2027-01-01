import Foundation
import Testing
import WebKit
@testable import ArchCore

@MainActor
@Suite("タイル暖気", .serialized)
struct FavoriteWarmupTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func makeStore() -> BrowserStore {
        let store = BrowserStore(stateFileURL: directory.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.sharedFavorites.removeAll()
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal))
        store.warmup.settleTimeout = .seconds(10)
        store.warmup.settlePollInterval = .milliseconds(50)
        store.warmup.networkQuietDuration = .milliseconds(200)
        store.warmup.screenStableDuration = .milliseconds(200)
        return store
    }

    private func add(_ name: String, to store: BrowserStore) -> UUID {
        store.openTab(url: URL(string: "https://\(name).example")!, activate: false, isFavorite: true).id
    }

    @Test("常に暖気、遅い順、通常の順で選び、オフとロード済みを除外する")
    func candidates() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let normal = add("normal", to: store)
        let slow = add("slow", to: store)
        let slower = add("slower", to: store)
        let always = add("always", to: store)
        let off = add("off", to: store)
        store.warmup.recordInitialLoadDuration(tabID: slow, elapsedMs: 2000)
        store.warmup.recordInitialLoadDuration(tabID: slower, elapsedMs: 6000)
        store.warmup.recordInitialLoadDuration(tabID: slower, elapsedMs: 3000)
        store.warmup.setFavoriteWarmupPolicy(.always, forTabID: always)
        store.warmup.setFavoriteWarmupPolicy(.off, forTabID: off)
        let candidates = store.warmup.plannedFavoritePrewarmCandidates(maxCount: 6)
        #expect(candidates.map(\.id) == [always, slower, slow, normal])
        #expect(candidates.first(where: { $0.id == slower })?.lastInitialLoadDurationMs == 5000)
        store.selectTab(always)
        #expect(store.warmup.plannedFavoritePrewarmCandidates(maxCount: 1).map(\.id) == [slower])
        let data = try JSONEncoder().encode(store.sharedFavorites)
        #expect(try JSONDecoder().decode([BrowserTab].self, from: data).first { $0.id == off }?.resolvedWarmupPolicy == .off)
    }

    @Test("短いホバーと高温時の先読みを抑制し、暖気中のオフで解放する")
    func hoverCancellation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let id = add("hover", to: store)
        store.warmup.handleFavoriteTileHoverChanged(tabID: id, isHovered: true)
        #expect(store.warmup.hoveredTabID == id)
        store.warmup.handleFavoriteTileHoverChanged(tabID: id, isHovered: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!store.isTabLoaded(id))
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .serious))
        #expect(await store.warmup.hoverPrewarmFavoriteTab(id, perTabTimeout: .zero) == false)
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal))
        store.warmup.hoverDelay = .zero
        store.warmup.handleFavoriteTileHoverChanged(tabID: id, isHovered: true)
        for _ in 0..<50 where !store.isTabLoaded(id) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(store.warmup.prewarmingTabIDs.contains(id))
        store.warmup.setFavoriteWarmupPolicy(.off, forTabID: id)
        #expect(!store.isTabLoaded(id))
        #expect(!store.warmup.prewarmingTabIDs.contains(id))
        #expect(await store.warmup.hoverPrewarmFavoriteTab(id, perTabTimeout: .zero) == false)
    }

    @Test("低電力モードでは「常に暖気」のタイルとホバー時だけ暖気する (#173)")
    func lowPowerWarmsOnlyExplicitTiles() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let automatic = add("auto", to: store)
        let always = add("always", to: store)
        let hovered = add("hovered", to: store)
        store.warmup.setFavoriteWarmupPolicy(.always, forTabID: always)
        store.applySystemPowerProfile(.init(powerSource: .battery, isLowPowerMode: true, thermalState: .nominal))
        #expect(store.warmup.prewarmsOnlyExplicitTiles)

        store.handleMainWindowAppeared()
        let count = await store.warmup.prewarmFavoriteTabs(
            perTabTimeout: .zero, interTabCooldown: .zero, requireOpenWindow: true)
        #expect(count == 1)
        #expect(store.isTabLoaded(always))
        #expect(!store.isTabLoaded(automatic))
        #expect(await store.warmup.hoverPrewarmFavoriteTab(hovered, perTabTimeout: .zero))

        store.updatePowerSettings { $0.adaptiveBatteryPowerSaving = false }
        #expect(!store.warmup.prewarmsOnlyExplicitTiles)
    }

    @Test("電源切替では保持し、メモリ警告は古い自動タイルから、重大時は常に暖気も解放する")
    func pressure() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let old = add("old", to: store)
        let recent = add("recent", to: store)
        let always = add("always", to: store)
        let newest = add("newest", to: store)
        store.warmup.setFavoriteWarmupPolicy(.always, forTabID: always)
        for (index, id) in [always, old, recent, newest].enumerated() {
            guard let i = store.sharedFavorites.firstIndex(where: { $0.id == id }) else { Issue.record("タイルなし"); return }
            store.sharedFavorites[i].lastAccessedAt = Date(timeIntervalSince1970: Double(index))
            store.ensureManagedTab(for: store.sharedFavorites[i], in: store.activeSpace)
            store.warmup.frozenTabIDs.insert(id)
        }
        store.applySystemPowerProfile(.init(powerSource: .battery, isLowPowerMode: false, thermalState: .nominal))
        #expect(store.warmup.frozenTabIDs.count == 4)
        #expect(store.handleMemoryPressure(level: .warning) == 2)
        #expect(store.warmup.frozenTabIDs == [always, newest])
        #expect(store.handleMemoryPressure(level: .critical) == 2)
        #expect(store.warmup.frozenTabIDs.isEmpty)
    }

    @Test("未操作の暖気タイルは凍結から復帰し、操作後は表示中の生成停止ボタンを検出する")
    func freezeAndResume() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!, activate: false, isFavorite: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        var finished = false
        // 初期の about:blank の完了と検証用 HTML の完了を区別する。
        managed.onDidFinishLoad = { _, url in
            if url?.host == "chatgpt.com" { finished = true }
        }
        // ウィンドウに載せない検証でも画面を撮れるように大きさを与える。
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        managed.webView.loadHTMLString("""
            <h1 style="font-size:64px">会話の画面</h1>
            <button hidden data-testid="stop-button"></button>
            <button style="position:fixed" data-testid="stop-button">Stop</button>
            """, baseURL: URL(string: "https://chatgpt.com/"))
        for _ in 0..<100 {
            if finished && !managed.webView.isLoading && managed.hasSettledInitialLoad { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(finished)
        try #require(!managed.webView.isLoading)
        try #require(managed.hasSettledInitialLoad)
        try #require(store.effectiveExperimentalSettings.masterSPIEnabled)
        try #require(!WebKitSPI.isSafeModeActive)
        #expect(await managed.isLikelyGeneratingInteractiveResponse() == false)
        await store.warmup.parkPrewarmedFavoriteTab(tabID: tab.id, spaceID: store.activeSpaceID)
        try #require(store.warmup.isTabWarmFrozen(tab.id))
        store.selectTab(tab.id)
        #expect(!store.warmup.isTabWarmFrozen(tab.id))
        for _ in 0..<100 where WebKitSPI.isSuspendedOrSuspending(managed.webView) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!WebKitSPI.isSuspendedOrSuspending(managed.webView))
        #expect(managed.hasBeenActivatedByUser)
        #expect(await managed.isLikelyGeneratingInteractiveResponse())
        store.openTab(url: URL(string: "about:blank")!, activate: true)
        #expect(await store.warmup.refreezeIdleFavoriteTabsIfNeeded(now: Date().addingTimeInterval(300)) == 0)
        #expect(!store.warmup.isTabWarmFrozen(tab.id))
    }

    @Test("スクリプトの失敗直後は凍結せず、収まれば凍結する (#184)")
    func scriptFailureDefersFreeze() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!, activate: false, isFavorite: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        var finished = false
        managed.onDidFinishLoad = { _, url in
            if url?.host == "example.test" { finished = true }
        }
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        // 接続を拒否されるポートのスクリプトで error イベントを起こす。
        managed.webView.loadHTMLString(
            "<script async src=\"http://127.0.0.1:1/missing.js\"></script><h1 style=\"font-size:64px\">shell</h1>",
            baseURL: URL(string: "http://example.test/")
        )
        for _ in 0..<100 where !(finished && !managed.webView.isLoading) {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(finished)
        try #require(store.warmup.isFavoriteFreezeAvailable)
        #expect(await managed.hasPendingScriptWork())
        store.warmup.settleTimeout = .zero
        await store.warmup.parkPrewarmedFavoriteTab(tabID: tab.id, spaceID: store.activeSpaceID)
        #expect(!store.warmup.isTabWarmFrozen(tab.id))
        store.warmup.settleTimeout = .seconds(10)
        for _ in 0..<100 {
            if await managed.hasPendingScriptWork() == false { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        await store.warmup.parkPrewarmedFavoriteTab(tabID: tab.id, spaceID: store.activeSpaceID)
        #expect(store.warmup.isTabWarmFrozen(tab.id))
    }

    @Test("白紙と画面の変化を見分ける")
    func fingerprint() {
        let count = PageFingerprint.width * PageFingerprint.height
        let white = PageFingerprint(pixels: Array(repeating: 255, count: count))
        var text = white.pixels
        for index in 0..<200 { text[index * 7] = 0 }
        let page = PageFingerprint(pixels: text)
        var caret = text
        for index in 0..<20 { caret[count - 1 - index] = 0 }
        #expect(white.isBlank)
        #expect(!page.isBlank)
        #expect(page.differs(from: white))
        #expect(!page.differs(from: PageFingerprint(pixels: caret)))
    }

    @Test("通信が続く間と白紙の間は凍結せず、収まれば凍結する")
    func freezeWaitsForNetworkAndContent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try await SlowPageServer.start()
        defer { server.stop() }
        let store = makeStore()
        let tab = store.openTab(url: server.url("/settle"), activate: false, isFavorite: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        managed.startInitialLoadIfNeeded()
        for _ in 0..<200 where !(managed.hasSettledInitialLoad && !managed.webView.isLoading) {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(managed.hasSettledInitialLoad)
        try #require(store.warmup.isFavoriteFreezeAvailable)
        // didFinish の時点では白紙で、データの取得が続いている。
        #expect(await managed.capturePageFingerprint()?.isBlank == true)
        #expect(!managed.isNetworkQuiet(for: .zero))
        let started = ContinuousClock.now
        await store.warmup.parkPrewarmedFavoriteTab(tabID: tab.id, spaceID: store.activeSpaceID)
        #expect(store.warmup.isTabWarmFrozen(tab.id))
        #expect(ContinuousClock.now - started >= .seconds(1))
    }

    @Test("白紙の中継ページではなく、本文が出るまでを読み込み時間にする")
    func loadDurationSkipsRelayPage() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try await SlowPageServer.start()
        defer { server.stop() }
        let store = makeStore()
        let tab = store.openTab(url: server.url("/relay"), activate: false, isFavorite: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        var duration: Int?
        for _ in 0..<300 {
            duration = store.sharedFavorites.first { $0.id == tab.id }?.lastInitialLoadDurationMs
            if duration != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(managed.webView.url?.path == "/app")
        #expect(try #require(duration) >= 1400)
    }

    @Test("暖気の読み込みは同時に数枚までにする")
    func prewarmsAFewAtATime() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try await SlowPageServer.start()
        defer { server.stop() }
        let store = makeStore()
        store.warmup.settleTimeout = .zero
        let ids = (1...4).map {
            store.openTab(url: server.url("/late/\($0)"), activate: false, isFavorite: true).id
        }
        #expect(store.warmup.favoritePrewarmConcurrency == 3)
        let prewarm = Task {
            await store.warmup.prewarmFavoriteTabs(
                perTabTimeout: .seconds(10), interTabCooldown: .zero, postFinishHydrationDelay: .zero)
        }
        try await Task.sleep(for: .milliseconds(700))
        #expect(ids.count { store.isTabLoaded($0) } == 3)
        #expect(await prewarm.value == 4)
        #expect(ids.allSatisfy { store.isTabLoaded($0) })

        store.applySystemPowerProfile(.init(powerSource: .battery, isLowPowerMode: false, thermalState: .nominal))
        #expect(store.warmup.favoritePrewarmConcurrency == 2)
    }

    @Test("起動時の暖気が0件になる理由を返す")
    func startupBlocker() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        #expect(store.warmup.startupPrewarmBlocker == nil)
        let id = add("tile", to: store)
        #expect(store.warmup.startupPrewarmBlocker == nil)
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: true, thermalState: .nominal))
        #expect(store.warmup.startupPrewarmBlocker == .lowPowerWithoutAlwaysTile)
        store.warmup.setFavoriteWarmupPolicy(.always, forTabID: id)
        #expect(store.warmup.startupPrewarmBlocker == nil)
        store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: false, thermalState: .serious))
        #expect(store.warmup.startupPrewarmBlocker == .thermalPressure)
        store.warmup.setFavoriteWarmupPolicy(.off, forTabID: id)
        #expect(store.warmup.startupPrewarmBlocker == .allTilesOff)
        store.updatePowerSettings { $0.prewarmFavoriteTabs = false }
        #expect(store.warmup.startupPrewarmBlocker == nil)
    }

    @Test("総スイッチがオフなら凍結は使えない (#184)")
    func freezeUnavailableWithoutSPI() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        store.updateExperimentalSettings { $0.masterSPIEnabled = false }
        #expect(!store.warmup.isFavoriteFreezeAvailable)
    }

    @Test("裏で暖気中のタイルも読み込みが届いたら点滅する (#184)")
    func prewarmingTilePulses() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!, activate: false, isFavorite: true)
        store.warmup.prewarmingTabIDs.insert(tab.id)
        store.pulses.clear(tab.id)
        store.handleTabDidCommitNavigation(tabID: tab.id)
        #expect(store.pulses.token(for: tab.id) == 1)
    }
}
