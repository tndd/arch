import AppKit
import Foundation
import Testing
@testable import ArchCore

/// 全体調査で見つけた不具合の回帰テスト。
@Suite("ReviewRegression", .serialized)
@MainActor
struct ReviewRegressionTests {
    private func makeStore(_ dir: URL? = nil) -> BrowserStore {
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("arch-review-\(UUID().uuidString)")
        return BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    }

    private let blank = URL(string: "about:blank")!

    @Test("⌘⇧K は、表示中のタイルを別のタブへ切り替えない")
    func clearTodayKeepsFavorite() {
        let store = makeStore()
        let favorite = store.sharedFavorites[0].id
        store.activeSpace.activeTabID = favorite
        store.clearTodayTabs()
        #expect(store.activeTab?.id == favorite)
        #expect(store.activeSpace.todayTabs.isEmpty)
    }

    @Test("⌘⇧K は、今のスペースのフローだけを消し、ストックを開かない")
    func clearTodayTouchesOnlyCurrentFlow() {
        let store = makeStore()
        let folder = TabFolder(name: "F")
        let flow = (0..<3).map { BrowserTab(title: "flow\($0)", urlString: "https://f\($0).example/") }
        let stock = [
            BrowserTab(title: "stock", urlString: "https://s.example/", isPinned: true),
            BrowserTab(title: "in folder", urlString: "https://i.example/", folderID: folder.id)
        ]
        store.spaces[0].folders = [folder]
        store.spaces[0].tabs = [stock[0], flow[0], stock[1], flow[1], flow[2]]
        store.spaces[1].tabs = [BrowserTab(title: "other", urlString: "https://o.example/")]
        store.activeSpaceID = store.spaces[0].id
        store.spaces[0].activeTabID = flow[1].id
        let (grid, other, loaded) = (store.sharedFavorites, store.spaces[1], store.loadedTabIDs)

        store.clearTodayTabs()
        #expect(store.spaces[0].tabs == stock)
        #expect(store.spaces[0].folders == [folder])
        #expect(store.sharedFavorites == grid)
        #expect(store.spaces[1] == other)
        #expect(store.activeTabID == nil)
        #expect(store.loadedTabIDs.subtracting(loaded).isEmpty)

        store.performToastAction()
        #expect(store.spaces[0].tabs.map(\.id) == [stock[0], flow[0], stock[1], flow[1], flow[2]].map(\.id))
        #expect(store.activeTabID == flow[1].id)

        // 分割で隣に見えていたストックは、そのまま残す。
        store.spaces[0].split = TabSplit(leadingID: flow[1].id, trailingID: stock[0].id)
        store.clearTodayTabs()
        #expect(store.activeTabID == stock[0].id && store.spaces[0].split == nil)
    }

    @Test("題名の変化で履歴を増やさず、前のページの題名も残さない")
    func titleChangesDoNotAddHistory() {
        let store = makeStore()
        let a = store.openTab(url: blank, activate: false), b = store.openTab(url: blank)
        store.updateTabMetadata(tabID: a.id, title: nil, urlString: "https://chat.example/")
        store.updateTabMetadata(tabID: b.id, title: nil, urlString: "https://news.example/")
        for i in 1...3 {
            store.updateTabMetadata(tabID: a.id, title: "(\(i)) Chat", urlString: nil)
            store.updateTabMetadata(tabID: b.id, title: "News \(i)", urlString: nil)
        }
        #expect(store.history.entries.map(\.title) == ["News 3", "(3) Chat"])
        store.updateTabMetadata(tabID: a.id, title: nil, urlString: "https://other.example/")
        #expect(store.history.entries[0].title == "https://other.example/")
        #expect(store.history.entries[2].title == "(3) Chat")
    }

    @Test("訪問から時間が経った履歴の題名は、変わり続ける題名で書き換えない")
    func oldVisitKeepsItsTitle() {
        let store = makeStore()
        store.history.record(title: "元の題名", urlString: "https://a.example/")
        store.history.updateTitle("(1) 新着", urlString: "https://a.example/", now: Date().addingTimeInterval(60))
        #expect(store.history.entries[0].title == "元の題名")
    }

    @Test("タイルのリンクは、いま見ているスペースで開く。作成時のスペースが消えていても開く")
    func linksOpenInCurrentSpace() {
        let store = makeStore()
        let first = store.spaces[0].id, second = store.spaces[1].id
        let favorite = store.sharedFavorites[0]
        let managed = store.ensureManagedTab(for: favorite, in: store.activeSpace)
        defer { store.unloadWebView(for: favorite.id) }
        store.selectSpace(second)
        store.selectTab(favorite.id)
        managed.onOpenNewTab?(URL(string: "https://a.example/")!, managed.spaceID)
        #expect(store.activeSpaceID == second)
        store.deleteSpace(first)
        managed.onOpenBackgroundTab?(URL(string: "https://b.example/")!, managed.spaceID)
        #expect(store.activeSpace.tabs.contains { $0.urlString == "https://b.example/" })
    }

    @Test("スペースの作成と復元でも、直前のタブを休ませる", arguments: [true, false])
    func spaceChangeBackgroundsPreviousTab(creates: Bool) {
        let store = makeStore()
        let other = store.spaces[1].id
        store.archiveSpace(other)
        let tab = store.openTab(url: blank)
        _ = store.ensureManagedTab(for: tab, in: store.activeSpace)
        defer { store.unloadWebView(for: tab.id) }
        if creates { store.createSpace(name: "新規") } else { store.unarchiveSpace(other) }
        #expect(store.tabActivity[tab.id].isSilentlyBackgrounded)
    }

    @Test("読めない履歴は退避してから空で始める")
    func corruptHistoryIsBackedUp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arch-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let broken = Data("[{\"broken\":".utf8)
        try broken.write(to: dir.appendingPathComponent("history.json"))
        makeStore(dir).saveImmediately()
        let backup = try #require(FileManager.default.contentsOfDirectory(atPath: dir.path)
            .first { $0.hasPrefix("history.backup-") })
        #expect(try Data(contentsOf: dir.appendingPathComponent(backup)) == broken)
    }

    @Test("変更が続いても、保存を 10 秒より先へ延ばさない")
    func saveIsNotPostponedForever() {
        var debouncer = SaveDebouncer(quietDelay: 1.5)
        let start = Date()
        var delays: [TimeInterval] = []
        for second in 0...10 { delays.append(debouncer.delay(now: start.addingTimeInterval(Double(second)))) }
        #expect(delays[0] == 1.5 && delays[8] == 1.5)
        #expect(delays[9] == 1 && delays[10] == 0)
        #expect(debouncer.delay(now: start.addingTimeInterval(60)) == 1.5)
    }

    @Test("固定タブとタイルを消しても、元の位置へ戻せる")
    func deletedTabsReturnToTheirPlace() {
        let store = makeStore()
        let tabs = store.activeSpace.tabs.map(\.id), favorites = store.sharedFavorites.map(\.id)
        let pinned = store.activeSpace.tabs.first { $0.isPinned }!.id
        store.selectTab(pinned)
        defer { store.unloadWebView(for: pinned) }
        store.deleteTab(pinned)
        #expect(store.toastActionTitle != nil)
        store.performToastAction()
        #expect(store.activeSpace.tabs.map(\.id) == tabs)
        #expect(store.activeTab?.id == pinned)
        #expect(!store.canReopenClosedTab)

        store.deleteTabs(favorites)
        #expect(store.sharedFavorites.isEmpty)
        store.performToastAction()
        #expect(store.sharedFavorites.map(\.id) == favorites)

        store.clearTodayTabs()
        store.performToastAction()
        #expect(store.activeSpace.tabs.map(\.id) == tabs)
    }

    @Test("Today タブを閉じるだけなら通知しない")
    func closingTodayTabIsQuiet() {
        let store = makeStore()
        let tab = store.openTab(url: blank)
        store.closeOrSleepTab(tab.id)
        #expect(store.toastMessage == nil)
    }

    @Test("スペースを消すとサイトデータも消す。戻した場合と、タイルが使う場合は残す")
    func deletedSpaceRemovesWebsiteData() async {
        let store = makeStore()
        var removed: [UUID] = []
        store.websiteDataRemover = { removed.append($0) }
        let order = store.spaces.map(\.id)
        let second = store.spaces[1]
        store.deleteSpace(second.id)
        store.performToastAction()
        #expect(store.spaces.map(\.id) == order)
        await store.removeUnusedWebsiteData()
        #expect(removed.isEmpty)

        store.deleteSpace(second.id)
        #expect(store.makePersistedSnapshot().pendingWebsiteDataRemovals == [second.profileID])
        await store.removeUnusedWebsiteData()
        #expect(removed == [second.profileID])
        #expect(store.pendingWebsiteDataRemovals.isEmpty)

        let first = store.spaces[0]
        #expect(store.favoritesProfileID == first.profileID)
        store.createSpace(name: "残す")
        store.deleteSpace(first.id)
        await store.removeUnusedWebsiteData()
        #expect(removed == [second.profileID])
    }

    @Test("履歴を消すと、行動ログの URL と題名も消える")
    func clearingHistoryRedactsLog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arch-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = BehaviorLogger(directory: dir)
        logger.log(kind: "navigation", url: "https://a.example/", title: "A")
        logger.log(kind: "navigation", url: "https://b.example/", title: "B")
        let day = try #require(BehaviorLogReader.availableDayStamps(in: dir).first)
        logger.redactPages(urls: ["https://a.example/"])
        #expect(Set(BehaviorLogReader.events(in: dir, dayStamp: day).map(\.url)) == [nil, "https://b.example/"])
        logger.redactPages(urls: nil)
        logger.log(kind: "later")
        let events = BehaviorLogReader.events(in: dir, dayStamp: day)
        #expect(events.count == 3 && events.allSatisfy { $0.url == nil && $0.title == nil })
    }

    @Test("2 つのタブの翻訳は順番に進み、移動したページの翻訳は捨てる")
    func translationsAreQueued() {
        let store = makeStore()
        let ids = [UUID(), UUID(), UUID()]
        for id in ids {
            let token = UUID()
            store.translator.tokens[id] = token
            store.translator.statuses[id] = .translating(completed: 0, total: 1, sourceCode: "en", targetCode: "ja")
            store.translator.queue.append(PendingTranslationJob(token: token, tabID: id, segments: [], sourceCode: "en", targetCode: "ja"))
            store.translator.startNextJobIfIdle()
        }
        #expect(store.translator.runningJob?.tabID == ids[0])
        store.translator.cancel(forTab: ids[1])
        #expect(store.translator.statuses[ids[1]] == .idle)
        store.translator.runningJob = nil
        store.translator.startNextJobIfIdle()
        #expect(store.translator.runningJob?.tabID == ids[2])
    }

    @Test("アドレス欄の解釈", arguments: [
        ("node.js", nil), ("3.14", nil), ("main.swift", nil), ("foo@example.com", nil), ("999.1.1.1", nil),
        ("192.168.1.10:8080", "http://192.168.1.10:8080"), ("8.8.8.8", "https://8.8.8.8"),
        ("router.local", "http://router.local"), ("about:blank", "about:blank"),
        ("example.com/main.js", "https://example.com/main.js"), ("nodejs.org", "https://nodejs.org"),
        ("日本語.jp", "https://xn--wgv71a119e.jp")
    ] as [(String, String?)])
    func addressInterpretation(input: String, expected: String?) {
        let url = URLResolver.resolve(input)
        if let expected {
            #expect(url?.absoluteString == expected)
        } else {
            #expect(url?.host == "www.google.com")
        }
    }

    @Test("ファイル名に attachment を含むだけではダウンロードしない")
    func dispositionTypeOnly() {
        func downloads(_ value: String) -> Bool {
            BrowserDownloadManager.shouldDownloadNavigationResponse(
                canShowMIMEType: true, isForMainFrame: true, contentDisposition: value, mimeType: "application/pdf")
        }
        #expect(!downloads("inline; filename=\"attachment.pdf\""))
        #expect(downloads(" Attachment ; filename=a.pdf"))
    }

    @Test("本体が先に破棄されても、残った処理は安全に終わる")
    func separatedStoresOutliveTheBrowser() async {
        var store: BrowserStore? = makeStore()
        weak var released = store
        let history = store!.history, translator = store!.translator, vault = store!.vault
        store = nil
        #expect(released == nil)
        history.record(title: "A", urlString: "https://a.example/")
        history.clear()
        await history.prepareIfNeeded()
        translator.translatePage(forTabID: UUID())
        translator.detectLanguage(ofTab: UUID(), url: URL(string: "https://a.example/"))
        #expect(translator.activeStatus == .idle)
        #expect(vault.itemsForActiveSite.isEmpty)
        await vault.lock()
    }
}
