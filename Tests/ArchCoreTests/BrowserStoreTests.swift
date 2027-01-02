import Foundation
import Testing
@testable import ArchCore

// 旧 ArchCheck §6 / §17 / §23(後半) / §24 / §25 からの移行。
// 対応表:
//   "BrowserStore Cmd+D Pin, Folders, Drag Reorder, History, Zoom, Appearance, and Persistence" -> storeComposite()
//   "Space.isPinnedSectionCollapsed hides pinned tabs from orderedVisibleTabs and persists"     -> pinnedSectionCollapse()
//   "Pinned & Favorite tabs reset to home URL on Cmd+W and app restart, launching on empty canvas with Cmd+T CommandBar" -> pinnedFavoriteLifecycle()
//   "New tabs open at the top of their section (Today, Favorites, Pinned, folder) preserving existing order"              -> newTabsOpenAtTopOfSection()
//   "Display hold keeps the previous tab on screen until a newly selected tab's WebView settles its first load"           -> displayHold()
// Issue #38 で追加:
//   legacyShapedStateStillLoads() / keyDroppedStateStillLoads() / unusableStateFileIsBackedUp() / firstLaunchCreatesNoBackup()
@Suite("BrowserStore", .serialized)
struct BrowserStoreTests {

    @MainActor
    @Test("状態ファイルを差し替えた起動は広告ルールのキャッシュもその隣に置く (#182)")
    func customStateFileKeepsAdBlockManifestBesideIt() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        #expect(store.adBlockManifestCacheURL?.deletingLastPathComponent().path == dir.path)
    }

    @MainActor
    @Test("BrowserStore Cmd+D Pin, Folders, Drag Reorder, History, Zoom, Appearance, and Persistence")
    func storeComposite() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-check-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let initialCount = store.spaces.count
        let newSpace = store.createSpace(
            name: "Dev",
            themeColor: .blue
        )
        let tab = store.openTab(url: URL(string: "https://swift.org")!)
        // Cmd+D pin
        store.togglePinActiveTab()
        let pinnedOK = store.activeSpace.topLevelPinnedTabs.contains(where: { $0.id == tab.id && $0.pinnedURLString == "https://swift.org" })

        // Folder creation & moving tab into folder
        let folder = store.createFolder(name: "AI")
        let subFolder = store.createFolder(name: "Models", parentFolderID: folder.id)
        store.moveTab(tab.id, toFolderID: subFolder.id)
        let movedIntoSubfolder = store.activeSpace.tabs(inFolder: subFolder.id).contains(where: { $0.id == tab.id })

        // Cmd+W on pinned tab should keep tab in sidebar (sleep, not delete)
        store.closeActiveTab()
        let keptInSidebarAfterClose = store.activeSpace.tabs.contains(where: { $0.id == tab.id })

        // Deleting subfolder lifts tab to parent folder
        store.deleteFolder(id: subFolder.id)
        let liftedToParent = store.activeSpace.tabs(inFolder: folder.id).contains(where: { $0.id == tab.id })

        // History recording & persistence
        store.history.record(title: "Swift.org", urlString: "https://swift.org")
        store.history.record(title: "YouTube", urlString: "https://www.youtube.com/watch?v=123")
        let historyRecorded = store.history.entries.count == 2 && store.history.entries.first?.title == "YouTube"

        // Appearance settings & per-site zoom persistence
        store.updateAppearance {
            $0.sidebarFontSize = 15.0
            $0.uiScale = 1.15
            $0.favoriteColumns = 3
        }
        let zoomTab = store.openTab(url: URL(string: "https://example.org")!)
        store.selectTab(zoomTab.id)
        store.zoomInActiveTab()
        let zoomedIn = abs(store.activePageZoom - 1.1) < 0.001

        // Drag-and-drop reordering across Favorites, Folders, and Today
        // (fav2 is created first so the favorites list starts as [fav1, fav2]:
        //  new favorites enter at the top of the section, and this scenario
        //  drags fav1 forward onto fav2, landing it right after fav2)
        let fav2 = store.openTab(url: URL(string: "https://b.example")!, isFavorite: true)
        let fav1 = store.openTab(url: URL(string: "https://a.example")!, isFavorite: true)
        store.reorderOrMoveTab(fav1.id, onto: fav2.id)
        let favOrder = Array(store.sharedFavorites.prefix(2).map(\.id))
        let favReordered = favOrder == [fav2.id, fav1.id]

        let folderA = store.createFolder(name: "FolderA")
        let folderB = store.createFolder(name: "FolderB")
        store.reorderFolder(folderA.id, onto: folderB.id)
        let rootFolderNames = store.activeSpace.childFolders(of: nil).map(\.name)
        let folderReordered = (rootFolderNames.firstIndex(of: "FolderB") ?? 99) < (rootFolderNames.firstIndex(of: "FolderA") ?? 0)

        // Promote Today tab into Favorite via drop onto fav2
        let todayTab = store.openTab(url: URL(string: "https://c.example")!)
        store.reorderOrMoveTab(todayTab.id, onto: fav2.id)
        let promotedToFavorite = store.sharedFavorites.contains(where: { $0.id == todayTab.id })

        // Persist custom sidebar width
        store.setSidebarWidth(292)

        // Space archiving & restoration
        let archiveTarget = store.createSpace(
            name: "ArchiveMe",
            themeColor: .gray
        )
        store.archiveSpace(archiveTarget.id)
        let archivedOK = store.archivedSpaces.contains(where: { $0.id == archiveTarget.id })
            && !store.activeSpaces.contains(where: { $0.id == archiveTarget.id })
        store.unarchiveSpace(archiveTarget.id, activate: false)
        let unarchivedOK = store.activeSpaces.contains(where: { $0.id == archiveTarget.id })
            && !store.archivedSpaces.contains(where: { $0.id == archiveTarget.id })
        // Keep one archived space for persistence verification, then restore active space to newSpace
        store.archiveSpace(archiveTarget.id)
        store.selectSpace(newSpace.id)

        store.saveImmediately()

        let reloaded = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let storeOK = initialCount >= 2
            && pinnedOK
            && movedIntoSubfolder
            && keptInSidebarAfterClose
            && liftedToParent
            && historyRecorded
            && zoomedIn
            && favReordered
            && folderReordered
            && promotedToFavorite
            && archivedOK
            && unarchivedOK
            && reloaded.spaces.count == initialCount + 2
            && reloaded.archivedSpaces.contains(where: { $0.name == "ArchiveMe" })
            && reloaded.activeSpaceID == newSpace.id
            && reloaded.activeSpace.folders.contains(where: { $0.name == "AI" })
            && reloaded.activeSpace.tabs(inFolder: folder.id).first?.urlString == "https://swift.org"
            && reloaded.history.entries.count == 2
            && reloaded.appearanceSettings.sidebarFontSize == 15.0
            && reloaded.appearanceSettings.uiScale == 1.15
            && reloaded.appearanceSettings.favoriteColumns == 3
            && abs(reloaded.effectivePageZoom(forHost: "example.org") - 1.1) < 0.001
            && abs(reloaded.sidebarWidth - 292) < 0.1
        #expect(storeOK)
    }

    @MainActor
    @Test("Space.isPinnedSectionCollapsed hides pinned tabs from orderedVisibleTabs and persists")
    func pinnedSectionCollapse() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-collapse-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let pinnedTab = store.openTab(url: URL(string: "https://apple.com")!, isPinned: true)
        let todayTab = store.openTab(url: URL(string: "https://example.com")!, isPinned: false)
        let visibleBefore = store.activeSpace.orderedVisibleTabs.map(\.id)
        store.toggleActiveSpacePinnedCollapsed()
        let visibleAfter = store.activeSpace.orderedVisibleTabs.map(\.id)
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(visibleBefore.contains(pinnedTab.id)
            && !visibleAfter.contains(pinnedTab.id)
            && visibleAfter.contains(todayTab.id)
            && reloaded.activeSpace.isPinnedSectionCollapsed == true)
    }

    @MainActor
    @Test("Pinned & Favorite tabs reset to home URL on Cmd+W and app restart, launching on empty canvas with Cmd+T CommandBar")
    func pinnedFavoriteLifecycle() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-pinned-reset-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let freshLaunchOK = (store.activeTab == nil)
            && store.isCommandBarPresented
            && (store.commandBarMode == .newTab)

        let space = store.createSpace(
            name: "PinTest",
            themeColor: .gray
        )
        let pinnedTab = store.openTab(url: URL(string: "https://www.amazon.co.jp")!, inSpaceID: space.id, activate: true, isPinned: true)
        let favTab = store.openTab(url: URL(string: "https://www.youtube.com")!, inSpaceID: space.id, activate: false, isFavorite: true)

        // Simulate navigating both pinned & favorite tabs away from their fixed home URLs
        _ = store.ensureManagedTab(for: pinnedTab, in: store.activeSpace)
        store.selectTab(pinnedTab.id)
        let trailingSlashSameOK = !pinnedTab.isAwayFromPinnedURL(currentURLString: "https://www.amazon.co.jp/")
        let awayPathDetectedOK = pinnedTab.isAwayFromPinnedURL(currentURLString: "https://www.amazon.co.jp/dp/B001")
        if let tIdx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == pinnedTab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[tIdx].urlString = "https://www.amazon.co.jp/dp/B001"
            store.spaces[store.activeSpaceIndex].tabs[tIdx].title = "Amazon Product Page"
        }

        // Cmd+W on pinned tab should unload WebView, restore fixed home URL/title, and fall back to empty canvas
        store.closeActiveTab()
        let afterClosePinned = store.activeSpace.tabs.first(where: { $0.id == pinnedTab.id })
        let cmdWResetOK = trailingSlashSameOK
            && awayPathDetectedOK
            && !store.isTabLoaded(pinnedTab.id)
            && afterClosePinned?.urlString == "https://www.amazon.co.jp"
            && afterClosePinned?.title == "amazon.co.jp"
            && store.activeTab == nil

        // Navigate both pinned and favorite tabs away again, then simulate app restart
        store.selectTab(pinnedTab.id)
        if let pIdx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == pinnedTab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[pIdx].urlString = "https://www.amazon.co.jp/cart"
            store.spaces[store.activeSpaceIndex].tabs[pIdx].title = "Cart"
        }
        if let fIdx = store.sharedFavorites.firstIndex(where: { $0.id == favTab.id }) {
            store.sharedFavorites[fIdx].urlString = "https://www.youtube.com/watch?v=abc"
            store.sharedFavorites[fIdx].title = "Some Video"
        }
        store.saveImmediately()

        let restarted = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let restartedPinned = restarted.activeSpace.tabs.first(where: { $0.id == pinnedTab.id })
        let restartedFav = restarted.sharedFavorites.first(where: { $0.id == favTab.id })
        let restartOK = (restarted.activeTab == nil)
            && restarted.isCommandBarPresented
            && (restarted.commandBarMode == .newTab)
            && restartedPinned?.urlString == "https://www.amazon.co.jp"
            && restartedPinned?.title == "amazon.co.jp"
            && restartedFav?.urlString == "https://www.youtube.com"
            && restartedFav?.title == "youtube.com"

        #expect(freshLaunchOK && cmdWResetOK && restartOK)
    }

    @MainActor
    @Test("New tabs open at the top of their section (Today, Favorites, Pinned, folder) preserving existing order")
    func newTabsOpenAtTopOfSection() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-newtab-top-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        _ = store.createSpace(
            name: "TopTest",
            themeColor: .gray
        )

        // Today: each newly opened tab lands above the ones opened before it,
        // and the previously opened tabs keep their order among themselves
        let todayA = store.openTab(url: URL(string: "https://a.example")!)
        let todayB = store.openTab(url: URL(string: "https://b.example")!)
        let todayC = store.openTab(url: URL(string: "https://c.example")!)
        let todayOrderOK = store.activeSpace.todayTabs.map(\.id) == [todayC.id, todayB.id, todayA.id]
        let newTabActiveOK = store.activeTab?.id == todayC.id

        // Favorites: a newly opened favorite enters at the top of the shared grid
        let favA = store.openTab(url: URL(string: "https://fa.example")!, activate: false, isFavorite: true)
        let favB = store.openTab(url: URL(string: "https://fb.example")!, activate: false, isFavorite: true)
        let favoriteOrderOK = Array(store.sharedFavorites.prefix(2).map(\.id)) == [favB.id, favA.id]

        // Top-level Pinned: same top-of-section entry
        let pinA = store.openTab(url: URL(string: "https://pa.example")!, activate: false, isPinned: true)
        let pinB = store.openTab(url: URL(string: "https://pb.example")!, activate: false, isPinned: true)
        let pinnedOrderOK = store.activeSpace.topLevelPinnedTabs.map(\.id) == [pinB.id, pinA.id]

        // Folder tabs: a new tab enters at the top of its own folder only
        let folder = store.createFolder(name: "TopFolder")
        let folderA = store.openTab(url: URL(string: "https://ga.example")!, activate: false, folderID: folder.id)
        let folderB = store.openTab(url: URL(string: "https://gb.example")!, activate: false, folderID: folder.id)
        let folderOrderOK = store.activeSpace.tabs(inFolder: folder.id).map(\.id) == [folderB.id, folderA.id]

        // Sections stay isolated: opening tabs in other sections never
        // reorders the Today list built up earlier
        let todayUnchangedOK = store.activeSpace.todayTabs.map(\.id) == [todayC.id, todayB.id, todayA.id]

        #expect(todayOrderOK && newTabActiveOK && favoriteOrderOK && pinnedOrderOK && folderOrderOK && todayUnchangedOK)
    }

    // Display hold: selecting a tab whose WebView has not settled its first load yet
    // keeps the previously displayed tab on screen (no blank chrome-colored flash), and
    // the display switches once the new tab's first load settles.
    @MainActor
    @Test("Display hold keeps the previous tab on screen until a newly selected tab's WebView settles its first load")
    func displayHold() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-display-hold-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)

        // First tab: load local content and wait until the store marks it content-ready.
        let tabA = store.openTab(url: URL(string: "https://example.com")!)
        let managedA = store.ensureManagedTab(for: tabA, in: store.activeSpace)
        managedA.webView.loadHTMLString("<html><body>First</body></html>", baseURL: URL(string: "https://example.com"))
        // Generous deadlines: these waits poll for an async load condition,
        // and a loaded CI runner can take far longer than 2s to finish the
        // first WebView load. The assertions below are unchanged.
        let deadlineA = Date().addingTimeInterval(15.0)
        while !store.contentReadyTabIDs.contains(tabA.id) && Date() < deadlineA {
            try? await Task.sleep(for: .milliseconds(50))
        }
        store.ensureActiveTabLoaded()
        let firstDisplayed = store.contentReadyTabIDs.contains(tabA.id)
            && store.displayedManagedTab?.tabID == tabA.id

        // Second tab becomes active but has not loaded yet: the first tab stays on screen.
        let tabB = store.openTab(url: URL(string: "https://example.org")!)
        let heldWhileLoading = store.activeTab?.id == tabB.id
            && store.displayedManagedTab?.tabID == tabA.id

        // Once the second tab's first load settles, the display switches to it.
        let managedB = store.ensureManagedTab(for: tabB, in: store.activeSpace)
        managedB.webView.loadHTMLString("<html><body>Second</body></html>", baseURL: URL(string: "https://example.org"))
        let deadlineB = Date().addingTimeInterval(15.0)
        while !store.contentReadyTabIDs.contains(tabB.id) && Date() < deadlineB {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let switchedAfterLoad = store.displayedManagedTab?.tabID == tabB.id

        #expect(firstDisplayed)
        #expect(heldWhileLoading)
        #expect(switchedAfterLoad)
    }

    @MainActor
    @Test("Display hold with no previous tab keeps the unpainted WebView off screen until first load settles")
    func displayHoldWithoutPreviousTab() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-display-hold-cold-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)

        // The launch state: no tab has ever been displayed, so there is
        // no previous tab to hold. Selecting a tab creates its WebView,
        // but until the first load settles the display must stay empty
        // (the canvas placeholder) instead of flashing the fresh
        // WebView's unpainted background.
        let tab = store.openTab(url: URL(string: "https://example.com")!)
        _ = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let hiddenWhileLoading = !store.contentReadyTabIDs.contains(tab.id)
            && store.displayedManagedTab == nil

        // Once the first load settles, the tab takes the display.
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.loadHTMLString("<html><body>First</body></html>", baseURL: URL(string: "https://example.com"))
        let deadline = Date().addingTimeInterval(15.0)
        while !store.contentReadyTabIDs.contains(tab.id) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let displayedAfterLoad = store.displayedManagedTab?.tabID == tab.id

        #expect(hiddenWhileLoading)
        #expect(displayedAfterLoad)
    }

    @MainActor
    @Test("Display hold warms the active tab in-window and releases via fallback timeout even without didFinish")
    func displayHoldWarmsInWindowAndReleasesOnFallback() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-display-hold-fallback-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        // Use a blank-URL tab so WebKit does not auto-finish immediately, exercising warming & fallback
        let tab = BrowserTab(title: "Slow SPA", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        store.spaces[store.activeSpaceIndex].activeTabID = tab.id

        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let warmingBeforeReady = store.displayedManagedTab == nil
            && store.warmingManagedTabs.map(\.tabID) == [managed.tabID]

        // Wait past the bounded fallback timeout (1.5s) — Display Hold must release on its own
        let deadline = Date().addingTimeInterval(3.0)
        while !store.contentReadyTabIDs.contains(tab.id) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let releasedOnFallback = store.contentReadyTabIDs.contains(tab.id)
            && store.displayedManagedTab?.tabID == tab.id
            && store.warmingManagedTabs.isEmpty

        #expect(warmingBeforeReady)
        #expect(releasedOnFallback)
    }

    @MainActor
    @Test("Favorite grid is shared across Spaces, reuses one WebView/profile without switching Spaces, and survives Space deletion")
    func sharedFavoritesAcrossSpaces() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-shared-favs-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let space1 = store.spaces[0]
        let space2 = store.spaces[1]

        let gemini = store.openTab(url: URL(string: "https://gemini.google.com/app")!, inSpaceID: space1.id, activate: true, isFavorite: true)
        let managedInSpace1 = store.ensureManagedTab(for: gemini, in: store.activeSpace)

        // Switch to Space 2: the shared grid still contains Gemini, and selecting it keeps Space 2 active
        // while reusing the exact same ManagedWebTab instance.
        store.selectSpace(space2.id)
        #expect(store.activeSpaceID == space2.id)
        #expect(store.sharedFavorites.contains(where: { $0.id == gemini.id }))

        store.selectTab(gemini.id)
        #expect(store.activeSpaceID == space2.id)
        #expect(store.activeTab?.id == gemini.id)
        let managedInSpace2 = store.ensureManagedTab(for: gemini, in: store.activeSpace)
        #expect(managedInSpace1 === managedInSpace2)

        // Cmd+1 resolves the top favorite tab even in Space 2
        store.selectTabAtIndex(1)
        #expect(store.activeTab?.id == store.sharedFavorites.first?.id)

        // Deleting Space 1 does not delete shared favorites
        store.deleteSpace(space1.id)
        #expect(store.sharedFavorites.contains(where: { $0.id == gemini.id }))

        // Persistence preserves sharedFavorites & favoritesProfileID
        let savedProfileID = store.favoritesProfileID
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.sharedFavorites.contains(where: { $0.id == gemini.id }))
        #expect(reloaded.favoritesProfileID == savedProfileID)
    }

    @MainActor
    @Test("Legacy state.json migrates per-Space favorites into sharedFavorites while preserving the original profileID")
    func legacyStateMigratesPerSpaceFavoritesPreservingProfile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-legacy-fav-migrate-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let legacyProfileID = UUID()
        let workProfileID = UUID()
        let favA = BrowserTab(title: "Gemini", urlString: "https://gemini.google.com/app", isFavorite: true)
        let favB = BrowserTab(title: "Muse", urlString: "https://muse.ai/", isFavorite: true)
        let pinned = BrowserTab(title: "GitHub", urlString: "https://github.com", isPinned: true)

        let legacySpace1 = Space(
            name: "Space 1",
            profileID: legacyProfileID,
            tabs: [favA, pinned]
        )
        let legacySpace2 = Space(
            name: "Work",
            profileID: workProfileID,
            tabs: [favB]
        )

        let legacyState = PersistedBrowserState(
            spaces: [legacySpace1, legacySpace2],
            activeSpaceID: legacySpace1.id,
            sharedFavorites: nil,
            favoritesProfileID: nil,
            isSidebarVisible: true,
            adBlockSettings: AdBlockSettings(),
            darkModeSettings: DarkModeSettings()
        )
        let data = try JSONEncoder().encode(legacyState)
        try data.write(to: stateURL, options: .atomic)

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(store.sharedFavorites.map(\.id) == [favA.id, favB.id])
        #expect(store.favoritesProfileID == legacyProfileID)
        // Migrated favorites must no longer be duplicated inside per-Space tab arrays
        #expect(store.spaces[0].tabs.map(\.id) == [pinned.id])
        #expect(store.spaces[1].tabs.isEmpty)
    }

    /// Rewrites a saved state.json in place through JSONSerialization, so a test
    /// can shape it into a legacy or key-dropped variant.
    private func mutateSavedState(at url: URL, _ mutate: (inout [String: Any]) -> Void) -> Bool {
        guard let data = try? Data(contentsOf: url),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        mutate(&root)
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return false }
        return (try? out.write(to: url, options: .atomic)) != nil
    }

    @MainActor
    @Test("State written in a legacy shape (retired key present, newer keys missing) still loads")
    func legacyShapedStateStillLoads() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-legacy-state-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let original = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let spaceCount = original.spaces.count
        original.saveImmediately()

        // Shape the file the way an older build wrote it: the retired autoplay key
        // is present in experimentalSettings, and keys added later are absent.
        let shaped = mutateSavedState(at: stateURL) { root in
            if var exp = root["experimentalSettings"] as? [String: Any] {
                exp["enableInvisibleAutoplayBlock"] = true
                root["experimentalSettings"] = exp
            }
            if var power = root["powerSettings"] as? [String: Any] {
                power.removeValue(forKey: "quitOnSystemSleepOptIn")
                power.removeValue(forKey: "behaviorLogEnabled")
                root["powerSettings"] = power
            }
            if var adBlock = root["adBlockSettings"] as? [String: Any] {
                adBlock.removeValue(forKey: "customFilters")
                root["adBlockSettings"] = adBlock
            }
            if var bitwarden = root["bitwardenSettings"] as? [String: Any] {
                bitwarden.removeValue(forKey: "serverURL")
                root["bitwardenSettings"] = bitwarden
            }
        }
        #expect(shaped)

        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.spaces.count == spaceCount)
        #expect(reloaded.powerSettings.quitOnSystemSleep == false)
        #expect(reloaded.powerSettings.behaviorLogEnabled == true)
        #expect(reloaded.vault.settings.serverURL == "https://vault.bitwarden.com")
        #expect(reloaded.adBlockSettings.customFilters == AdBlockSettings().customFilters)
    }

    @MainActor
    @Test("State with keys dropped from every settings block still loads instead of resetting")
    func keyDroppedStateStillLoads() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-keydropped-state-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let original = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let spaceCount = original.spaces.count
        original.saveImmediately()

        // The Issue #38 direction: a newer build drops a key from each settings
        // block, and this build must still read the file rather than resetting.
        let shaped = mutateSavedState(at: stateURL) { root in
            let drops: [String: [String]] = [
                "experimentalSettings": ["masterSPIEnabled"],
                "adBlockSettings": ["blockTrackers"],
                "darkModeSettings": ["siteOverrides"],
                "translationSettings": ["targetLanguage"],
                "bitwardenSettings": ["isEnabled"],
                "powerSettings": ["idleSleepMinutes"],
            ]
            for (block, keys) in drops {
                if var dict = root[block] as? [String: Any] {
                    for key in keys { dict.removeValue(forKey: key) }
                    root[block] = dict
                }
            }
        }
        #expect(shaped)

        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.spaces.count == spaceCount)
        #expect(reloaded.experimentalSettings.masterSPIEnabled == true)
        #expect(reloaded.adBlockSettings.blockTrackers == true)
        #expect(reloaded.translator.settings.targetLanguage == "ja")
        #expect(reloaded.vault.settings.isEnabled == true)
        #expect(reloaded.powerSettings.idleSleepMinutes == 20)
    }

    @MainActor
    @Test("Unreadable state.json is backed up before seeding and the backup survives the seed save")
    func unusableStateFileIsBackedUp() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-state-backup-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let garbage = Data("this is not a state file".utf8)
        try? garbage.write(to: stateURL)

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(store.spaces.count == 2)

        let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        let backups = names.filter { $0.hasPrefix("state.backup-") && $0.hasSuffix(".json") }
        #expect(backups.count == 1)
        let backupURL = backups.first.map { tempDir.appendingPathComponent($0) }
        #expect(backupURL.flatMap { try? Data(contentsOf: $0) } == garbage)

        // The failure is on the behavior-log record.
        let logDir = tempDir.appendingPathComponent("BehaviorLog", isDirectory: true)
        let events = BehaviorLogReader.availableDayStamps(in: logDir)
            .flatMap { BehaviorLogReader.events(in: logDir, dayStamp: $0) }
        #expect(events.contains { $0.kind == "stateLoadFailed" })

        // Saving the seeded defaults must not touch the backup.
        store.saveImmediately()
        #expect(backupURL.flatMap { try? Data(contentsOf: $0) } == garbage)
    }

    @MainActor
    @Test("First launch without a state file seeds defaults and creates no backup")
    func firstLaunchCreatesNoBackup() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-first-launch-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(store.spaces.count == 2)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        #expect(!names.contains { $0.hasPrefix("state.backup-") })
    }

    @Test("Bottom space indicator hides when only one active Space exists (#66)")
    func bottomSpaceIndicatorVisibility() {
        #expect(SidebarView.shouldShowSpaceIndicator(activeSpaceCount: 0) == false)
        #expect(SidebarView.shouldShowSpaceIndicator(activeSpaceCount: 1) == false)
        #expect(SidebarView.shouldShowSpaceIndicator(activeSpaceCount: 2) == true)
        #expect(SidebarView.shouldShowSpaceIndicator(activeSpaceCount: 4) == true)
    }

    @MainActor
    @Test("Shift range selection and bulk drag/folder moves preserve visual order (#73)")
    func shiftMultiSelectAndBulkMoves() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-multiselect-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.sharedFavorites = []
        store.spaces[store.activeSpaceIndex].folders = []
        store.spaces[store.activeSpaceIndex].tabs = []

        let folder = store.createFolder(name: "Research")
        let t1 = store.openTab(url: URL(string: "https://one.example")!, activate: false)
        let t2 = store.openTab(url: URL(string: "https://two.example")!, activate: false)
        let t3 = store.openTab(url: URL(string: "https://three.example")!, activate: false)
        let t4 = store.openTab(url: URL(string: "https://four.example")!, activate: false)
        // Visible Flow order (newest opened at top): [t4, t3, t2, t1]
        #expect(store.activeSpace.todayTabs.map(\.id) == [t4.id, t3.id, t2.id, t1.id])

        // Plain click selects t4 and sets anchor
        store.handleTabClick(t4.id)
        #expect(store.activeTab?.id == t4.id)
        #expect(store.selectedTabIDs.isEmpty)

        // Shift-click t2 selects [t4, t3, t2] in visual order
        store.handleTabClick(t2.id, modifiers: .shift)
        #expect(store.selectedTabIDs == Set([t4.id, t3.id, t2.id]))
        #expect(store.effectiveActionTabIDs(for: t3.id) == [t4.id, t3.id, t2.id])

        // Cmd-click t3 toggles it out -> [t4, t2]
        store.handleTabClick(t3.id, modifiers: .command)
        #expect(store.selectedTabIDs == Set([t4.id, t2.id]))
        #expect(store.effectiveActionTabIDs(for: t4.id) == [t4.id, t2.id])

        // Bulk move [t4, t2] into folder preserves relative order
        store.moveTabsToPinned([t4.id, t2.id], folderID: folder.id, before: nil)
        #expect(store.activeSpace.tabs(inFolder: folder.id).map(\.id) == [t4.id, t2.id])
        #expect(store.activeSpace.todayTabs.map(\.id) == [t3.id, t1.id])

        // Bulk move from Stock (Folder) -> Grid (Favorites)
        store.moveTabsToFavorites([t4.id, t2.id], before: nil)
        #expect(store.sharedFavorites.map(\.id) == [t4.id, t2.id])
        #expect(store.activeSpace.tabs(inFolder: folder.id).isEmpty)

        // Bulk reorder back into Flow before t1
        store.reorderOrMoveTabs([t4.id, t2.id], onto: t1.id)
        #expect(store.sharedFavorites.isEmpty)
        #expect(store.activeSpace.todayTabs.map(\.id) == [t3.id, t4.id, t2.id, t1.id])

        // Switching spaces clears selection
        let otherSpace = store.spaces.first(where: { $0.id != store.activeSpaceID })!
        store.selectSpace(otherSpace.id)
        #expect(store.selectedTabIDs.isEmpty)

        // Bulk delete removes all selected tabs cleanly
        store.selectSpace(store.spaces[0].id)
        store.handleTabClick(t3.id)
        store.handleTabClick(t2.id, modifiers: .shift)
        let batch = store.effectiveActionTabIDs(for: t3.id)
        store.deleteTabs(batch)
        #expect(store.activeSpace.todayTabs.map(\.id) == [t1.id])
        #expect(store.selectedTabIDs.isEmpty)
    }

    @MainActor
    @Test("Sidebar drag selection returns single tab when dragging unselected row (#73)")
    func dragUnselectedRowTargetsSingleTab() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-drag-single-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.sharedFavorites = []
        store.spaces[store.activeSpaceIndex].tabs = []

        let t1 = store.openTab(url: URL(string: "https://a.example")!, activate: false)
        let t2 = store.openTab(url: URL(string: "https://b.example")!, activate: false)
        let t3 = store.openTab(url: URL(string: "https://c.example")!, activate: false)

        store.handleTabClick(t3.id)
        store.handleTabClick(t2.id, modifiers: .shift)
        #expect(store.selectedTabIDs == Set([t3.id, t2.id]))
        // Clicking/dragging t1 (not in selection) affects only t1
        #expect(store.effectiveActionTabIDs(for: t1.id) == [t1.id])
    }

    @MainActor
    @Test("Inline tab rename persists customTitle, overrides metadata updates, and resets cleanly (#74)")
    func inlineTabRenameLifecycleAndPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-rename-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com")!, activate: false, isPinned: true)

        // Start rename clears any active folder rename
        let folder = store.createFolder(name: "Docs")
        store.inlineRenamingFolderID = folder.id
        store.presentRenameTab(tabID: tab.id)
        #expect(store.inlineRenamingTabID == tab.id)
        #expect(store.inlineRenamingFolderID == nil)

        // Cancel leaves customTitle untouched
        store.cancelInlineTabRename(tabID: tab.id)
        #expect(store.inlineRenamingTabID == nil)
        #expect(store.tab(withID: tab.id)?.customTitle == nil)

        // Commit trims whitespace and overrides live displayTitle
        store.presentRenameTab(tabID: tab.id)
        store.commitInlineTabRename(tabID: tab.id, newTitle: "  My Docs  ")
        #expect(store.inlineRenamingTabID == nil)
        #expect(store.tab(withID: tab.id)?.customTitle == "My Docs")
        #expect(store.tab(withID: tab.id)?.displayTitle == "My Docs")

        // Blank commit keeps existing customTitle
        store.presentRenameTab(tabID: tab.id)
        store.commitInlineTabRename(tabID: tab.id, newTitle: "   ")
        #expect(store.inlineRenamingTabID == nil)
        #expect(store.tab(withID: tab.id)?.displayTitle == "My Docs")

        // Live page title update & resetToPinnedHome preserve customTitle
        if let tIdx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == tab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[tIdx].title = "Example Domain Updated"
            store.spaces[store.activeSpaceIndex].tabs[tIdx].urlString = "https://example.com/sub"
        }
        #expect(store.tab(withID: tab.id)?.displayTitle == "My Docs")
        store.resetTabToPinnedURL(tabID: tab.id)
        #expect(store.tab(withID: tab.id)?.displayTitle == "My Docs")

        // Persists across reload
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.tab(withID: tab.id)?.customTitle == "My Docs")
        #expect(reloaded.tab(withID: tab.id)?.displayTitle == "My Docs")

        // Resetting custom name restores live/pinned title
        reloaded.clearCustomTabTitle(id: tab.id)
        #expect(reloaded.tab(withID: tab.id)?.customTitle == nil)
        #expect(reloaded.tab(withID: tab.id)?.displayTitle != "My Docs")

        // Deleting a tab while renaming clears inlineRenamingTabID
        reloaded.presentRenameTab(tabID: tab.id)
        reloaded.deleteTab(tab.id)
        #expect(reloaded.inlineRenamingTabID == nil)
    }

    @MainActor
    @Test("placeTabs inserts single and multiple tabs at exact live-preview indices across Grid, Stock, Folder, and Flow")
    func placeTabsExactIndices() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-placetabs-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.sharedFavorites = []
        store.spaces[store.activeSpaceIndex].folders = []
        store.spaces[store.activeSpaceIndex].tabs = []

        let folder = store.createFolder(name: "Work")
        let g1 = store.openTab(url: URL(string: "https://g1.example")!, activate: false, isFavorite: true)
        let g2 = store.openTab(url: URL(string: "https://g2.example")!, activate: false, isFavorite: true)
        // New tabs open at top: [g2, g1]
        #expect(store.sharedFavorites.map(\.id) == [g2.id, g1.id])

        let f1 = store.openTab(url: URL(string: "https://f1.example")!, activate: false)
        let f2 = store.openTab(url: URL(string: "https://f2.example")!, activate: false)
        let f3 = store.openTab(url: URL(string: "https://f3.example")!, activate: false)
        store.renameTab(id: f2.id, title: "Custom F2")

        // Move f2 from Flow into Grid at exact index 1 (between g2 and g1)
        store.placeTabs([f2.id], at: .favorites(index: 1))
        #expect(store.sharedFavorites.map(\.id) == [g2.id, f2.id, g1.id])
        #expect(store.tab(withID: f2.id)?.displayTitle == "Custom F2")

        // Move [f3, f1] into folder at index 0
        store.placeTabs([f3.id, f1.id], at: .pinned(folderID: folder.id, index: 0))
        #expect(store.activeSpace.tabs(inFolder: folder.id).map(\.id) == [f3.id, f1.id])

        // Reorder f2 within Grid to index 0
        store.placeTabs([f2.id], at: .favorites(index: 0))
        #expect(store.sharedFavorites.map(\.id) == [f2.id, g2.id, g1.id])

        // Move [g2, f1] into Flow at index 0
        store.placeTabs([g2.id, f1.id], at: .today(index: 0))
        #expect(store.activeSpace.todayTabs.map(\.id) == [g2.id, f1.id])
        #expect(store.sharedFavorites.map(\.id) == [f2.id, g1.id])
        #expect(store.activeSpace.tabs(inFolder: folder.id).map(\.id) == [f3.id])
    }

    @Test("今のページをストックの URL にすると戻る先が変わり、トーストから元に戻せる (#214)")
    @MainActor
    func adoptCurrentPageAsStockURL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let stock = store.openTab(url: URL(string: "https://example.com/a")!, activate: true, isPinned: true)
        store.mutateTab(stock.id) { tab, _ in
            tab.customTitle = "自分の名前"
            tab.urlString = "https://example.com/b"
            tab.title = "B"
        }

        store.setCurrentPageAsPinnedURL(tabID: stock.id)
        var tab = try #require(store.tab(withID: stock.id))
        #expect(tab.pinnedURLString == "https://example.com/b")
        #expect(tab.pinnedTitle == "B")
        #expect(tab.customTitle == "自分の名前")
        #expect(!tab.canResetToPinnedURL)

        store.performToastAction()
        tab = try #require(store.tab(withID: stock.id))
        #expect(tab.pinnedURLString == "https://example.com/a")
        #expect(tab.urlString == "https://example.com/b")
        #expect(tab.canResetToPinnedURL)
    }

    @MainActor
    @Test("Stock tab formats navigated title as origin/current (including renamed tabs) and shows minus only when away (#96)")
    func stockTabTitleFormatAndMinusButtonCondition() {
        var tab = BrowserTab(
            title: "GitHub",
            urlString: "https://github.com/tndd/arch",
            pinnedURLString: "https://github.com/tndd/arch",
            pinnedTitle: "GitHub",
            isPinned: true
        )

        // At original Stock URL: plain title, no minus button (shows x instead)
        #expect(tab.sidebarRowTitle(liveTitle: "GitHub", currentURLString: "https://github.com/tndd/arch") == "GitHub")
        #expect(!tab.showsStockResetMinusButton(currentURLString: "https://github.com/tndd/arch"))
        #expect(!tab.showsStockResetMinusButton(currentURLString: "https://github.com/tndd/arch/"))

        // Navigated away from Stock URL: {origin}/{current} and minus button enabled
        tab.urlString = "https://github.com/tndd/arch/issues/96"
        tab.title = "Issue #96"
        #expect(tab.sidebarRowTitle(liveTitle: "Issue #96", currentURLString: tab.urlString) == "GitHub/Issue #96")
        #expect(tab.showsStockResetMinusButton(currentURLString: tab.urlString))

        // Renamed via customTitle: at original URL shows customTitle; when navigated away shows {customTitle}/{current}
        tab.customTitle = "Arch Repo"
        #expect(tab.sidebarRowTitle(liveTitle: "GitHub", currentURLString: "https://github.com/tndd/arch") == "Arch Repo")
        #expect(!tab.showsStockResetMinusButton(currentURLString: "https://github.com/tndd/arch"))
        #expect(tab.sidebarRowTitle(liveTitle: "Issue #96", currentURLString: "https://github.com/tndd/arch/issues/96") == "Arch Repo/Issue #96")
        #expect(tab.showsStockResetMinusButton(currentURLString: "https://github.com/tndd/arch/issues/96"))
    }

    @MainActor
    @Test("closeOrSleepTab in fullscreen transitions fallback tab cleanly and clears heldDisplayTabID without stalling (#93)")
    func closeOrSleepStockTabInFullscreenTransitionsCleanly() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-issue93-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.sharedFavorites = []
        store.spaces[store.activeSpaceIndex].tabs = []
        store.isFullScreen = true
        let stock = store.openTab(url: URL(string: "https://github.com/tndd/arch")!, activate: true, isPinned: true)
        let fallback = store.openTab(url: URL(string: "https://example.com/")!, activate: false)

        _ = store.ensureManagedTab(for: stock, in: store.activeSpace)
        store.contentReadyTabIDs.insert(stock.id)
        _ = store.ensureManagedTab(for: fallback, in: store.activeSpace)
        store.contentReadyTabIDs.insert(fallback.id)

        // Simulate navigated Stock tab while active in fullscreen
        store.selectTab(stock.id)
        store.navigateActiveTab(to: "https://github.com/tndd/arch/issues")
        #expect(store.activeTab?.id == stock.id)
        #expect(store.displayedManagedTab?.tabID == stock.id)

        store.closeOrSleepTab(stock.id)

        #expect(!store.isTabLoaded(stock.id))
        #expect(store.tab(withID: stock.id)?.urlString == "https://github.com/tndd/arch")
        #expect(store.activeTab?.id == fallback.id)
        #expect(store.displayedManagedTab?.tabID == fallback.id)

        // Sleeping when no fallback tab exists also clears displayedManagedTab cleanly
        store.deleteTab(fallback.id)
        store.selectTab(stock.id)
        store.contentReadyTabIDs.insert(stock.id)
        store.closeOrSleepTab(stock.id)
        #expect(store.activeTab == nil)
        #expect(store.displayedManagedTab == nil)
    }

    @MainActor
    @Test("External URL delivery opens Flow tabs in active Space, dismisses Command Bar, and filters unsupported schemes (#78)")
    func openExternalURLsLifecycle() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-exturl-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        // Cold launch starts with Command Bar open and no active tab
        #expect(store.isCommandBarPresented)
        #expect(store.activeTab == nil)

        // Unsupported schemes are ignored
        #expect(!BrowserStore.isSupportedExternalURL(URL(string: "javascript:alert(1)")!))
        #expect(!BrowserStore.isSupportedExternalURL(URL(string: "mailto:test@example.com")!))
        #expect(BrowserStore.isSupportedExternalURL(URL(string: "https://example.com/docs")!))
        #expect(BrowserStore.isSupportedExternalURL(URL(string: "http://localhost:3000/")!))
        #expect(BrowserStore.isSupportedExternalURL(URL(fileURLWithPath: "/tmp/index.html")))

        let ignored = store.openExternalURLs([URL(string: "mailto:test@example.com")!])
        #expect(ignored.isEmpty)
        #expect(store.isCommandBarPresented)

        // Delivering external http/https links opens Flow tabs and activates the last link
        let u1 = URL(string: "https://example.com/one")!
        let u2 = URL(string: "https://example.com/two")!
        let opened = store.openExternalURLs([u1, u2])
        #expect(opened.count == 2)
        #expect(!store.isCommandBarPresented)
        #expect(opened.allSatisfy { !$0.isPinned && !$0.isFavorite })
        #expect(store.activeTab?.urlString == u2.absoluteString)

        // Works cleanly even when all windows were previously closed
        store.handleMainWindowAppeared()
        store.handleMainWindowDisappeared()
        #expect(store.openMainWindowCount == 0)
        let u3 = URL(string: "https://example.com/reopen")!
        let reopenedTab = store.openExternalURL(u3)
        #expect(reopenedTab != nil)
        #expect(store.activeTab?.urlString == u3.absoluteString)
    }

    @MainActor
    @Test("Closed tab stack supports multi-step LIFO reopen, Clear Flow Tabs, capacity cap, and safe deleted-space handling (#81)")
    func reopenClosedTabStackLifecycle() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-reopen-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.sharedFavorites = []
        store.spaces[store.activeSpaceIndex].tabs = []

        // 1. Close multiple tabs and reopen in LIFO order
        let t1 = store.openTab(url: URL(string: "https://one.example")!, activate: true)
        store.renameTab(id: t1.id, title: "First Custom")
        let t2 = store.openTab(url: URL(string: "https://two.example")!, activate: true)
        let t3 = store.openTab(url: URL(string: "https://three.example")!, activate: true)

        store.deleteTab(t1.id)
        store.deleteTab(t2.id)
        store.deleteTab(t3.id)
        #expect(store.closedTabStack.count == 3)

        let r3 = store.reopenLastClosedTab()
        #expect(r3?.urlString == "https://three.example")
        #expect(store.activeTab?.id == r3?.id)

        let r2 = store.reopenLastClosedTab()
        #expect(r2?.urlString == "https://two.example")

        let r1 = store.reopenLastClosedTab()
        #expect(r1?.urlString == "https://one.example")
        #expect(r1?.customTitle == "First Custom")
        #expect(!store.canReopenClosedTab)
        #expect(store.reopenLastClosedTab() == nil)

        // 2. Clear Flow Tabs records all cleared tabs so they can be restored
        store.clearTodayTabs()
        #expect(store.activeSpace.todayTabs.isEmpty)
        #expect(store.closedTabStack.count == 3)
        let restoredAfterClear = store.reopenLastClosedTab()
        #expect(restoredAfterClear != nil)

        // 3. Space deletion prunes closed entries belonging to the deleted space safely
        let secondSpace = store.createSpace(
            name: "TempSpace",
            themeColor: .gray
        )
        store.selectSpace(secondSpace.id)
        let st = store.openTab(url: URL(string: "https://temp-space.example")!, inSpaceID: secondSpace.id, activate: true)
        store.deleteTab(st.id)
        #expect(store.closedTabStack.contains(where: { $0.spaceID == secondSpace.id }))
        store.deleteSpace(secondSpace.id)
        #expect(!store.closedTabStack.contains(where: { $0.spaceID == secondSpace.id }))

        // 4. Capacity cap enforced (<= maxClosedTabStackCount)
        for i in 0..<(BrowserStore.maxClosedTabStackCount + 10) {
            let tab = store.openTab(url: URL(string: "https://cap-\(i).example")!, activate: false)
            store.deleteTab(tab.id)
        }
        #expect(store.closedTabStack.count == BrowserStore.maxClosedTabStackCount)
    }

    @MainActor
    @Test("Page zoom adjusts percentage accurately and ManagedWebTab builds print operation (#84)")
    func zoomIndicatorAndPrintOperation() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-zoom-print-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com/article")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.runtime.title = "Sample Article"

        #expect(store.activePageZoomPercentage == 100)

        store.zoomInActiveTab()
        #expect(store.activePageZoomPercentage == 110)

        store.resetZoomTo100Percent()
        #expect(store.activePageZoomPercentage == 100)

        let op = managed.makePrintOperation()
        #expect(op != nil)
        #expect(op?.jobTitle == "Sample Article")
        #expect(op?.printInfo.horizontalPagination == .fit)
    }

    @MainActor
    @Test("Empty folder creation assigns a short animal name placeholder and allows committing blank or custom names (#88)")
    func emptyFolderCreationUsesShortAnimalNamePlaceholder() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-folder-animal-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.spaces[store.activeSpaceIndex].folders = []

        // Creating with empty name assigns a short animal name
        let f1 = store.createFolder(name: "")
        #expect(TabFolder.defaultAnimalNames.contains(f1.name))

        // beginNewFolderInline sets faint placeholder and commits it when left blank
        store.beginNewFolderInline()
        let renamingID = store.inlineRenamingFolderID
        let placeholder = store.inlineFolderPlaceholderName
        #expect(renamingID != nil)
        #expect(placeholder != nil && TabFolder.defaultAnimalNames.contains(placeholder!))
        #expect(placeholder != f1.name)

        store.commitInlineFolderRename(folderID: renamingID!, newName: "   ")
        #expect(store.inlineRenamingFolderID == nil)
        #expect(store.inlineFolderPlaceholderName == nil)
        #expect(store.activeSpace.folders.first(where: { $0.id == renamingID })?.name == placeholder)

        // Providing a custom name overrides the animal placeholder
        store.beginNewFolderInline()
        let f3ID = store.inlineRenamingFolderID!
        store.commitInlineFolderRename(folderID: f3ID, newName: "Design")
        #expect(store.activeSpace.folders.first(where: { $0.id == f3ID })?.name == "Design")
    }

    @MainActor
    @Test("Per-tab session profiles isolate WKWebsiteDataStore per tab, persist, duplicate, and reset safely on deletion (#92)")
    func perTabSessionIsolationLifecycle() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-tab-session-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tabA = store.openTab(url: URL(string: "https://example.com/account")!, activate: true)
        let defaultStoreID = store.resolvedWebsiteDataStoreID(for: tabA, in: store.activeSpace)
        #expect(defaultStoreID == store.activeSpace.profileID)

        // Create and assign isolated session profile to tabA
        let profile1 = store.createSessionProfile(name: "サブアカウント")
        store.setTabSessionProfile(tabA.id, profileID: profile1.id)
        let updatedA = store.tab(withID: tabA.id)!
        #expect(updatedA.sessionProfileID == profile1.id)
        #expect(store.resolvedWebsiteDataStoreID(for: updatedA, in: store.activeSpace) == profile1.id)

        let managedA = store.ensureManagedTab(for: updatedA, in: store.activeSpace)
        #expect(managedA.webView.configuration.websiteDataStore.identifier == profile1.id)

        // Duplicate tab into a brand-new isolated session for multi-account side-by-side browsing
        let tabB = store.duplicateTabInNewSession(tabA.id)!
        #expect(tabB.urlString == updatedA.urlString)
        #expect(tabB.sessionProfileID != nil)
        #expect(tabB.sessionProfileID != profile1.id)
        let managedB = store.ensureManagedTab(for: tabB, in: store.activeSpace)
        #expect(managedB.webView.configuration.websiteDataStore.identifier == tabB.sessionProfileID)
        #expect(managedA.webView.configuration.websiteDataStore.identifier != managedB.webView.configuration.websiteDataStore.identifier)

        // Persists across reload
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        #expect(reloaded.sessionProfiles.contains(where: { $0.id == profile1.id && $0.name == "サブアカウント" }))
        #expect(reloaded.tab(withID: tabA.id)?.sessionProfileID == profile1.id)

        // Deleting a session profile resets affected tabs cleanly to Space default
        reloaded.deleteSessionProfile(id: profile1.id)
        #expect(!reloaded.sessionProfiles.contains(where: { $0.id == profile1.id }))
        #expect(reloaded.tab(withID: tabA.id)?.sessionProfileID == nil)
    }

    @MainActor
    @Test func favoriteTileReclickResetsToHomeURL() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-tile-reclick-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let space = store.createSpace(
            name: "TileResetTest",
            themeColor: .gray
        )
        let fav = store.openTab(
            url: URL(string: "https://example.com")!,
            inSpaceID: space.id,
            activate: true,
            isFavorite: true
        )
        let pinned = store.openTab(
            url: URL(string: "https://www.apple.com")!,
            inSpaceID: space.id,
            activate: true,
            isPinned: true
        )

        // Simulate navigating both favorite tile and stock tab away from their home URLs
        if let fIdx = store.sharedFavorites.firstIndex(where: { $0.id == fav.id }) {
            store.sharedFavorites[fIdx].urlString = "https://example.com/articles/123"
            store.sharedFavorites[fIdx].title = "Article 123"
        }
        if let pIdx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == pinned.id }) {
            store.spaces[store.activeSpaceIndex].tabs[pIdx].urlString = "https://www.apple.com/mac"
            store.spaces[store.activeSpaceIndex].tabs[pIdx].title = "Mac"
        }

        // First click selects the inactive tile without resetting it
        store.toastMessage = nil
        store.handleTabClick(fav.id)
        #expect(store.activeTab?.id == fav.id)
        #expect(store.tab(withID: fav.id)?.urlString == "https://example.com/articles/123")
        #expect(store.toastMessage == nil)

        // Modifier-clicks on active tile do not reset it
        store.handleTabClick(fav.id, modifiers: .command)
        #expect(store.tab(withID: fav.id)?.urlString == "https://example.com/articles/123")
        store.handleTabClick(fav.id, modifiers: .shift)
        #expect(store.tab(withID: fav.id)?.urlString == "https://example.com/articles/123")

        // Second plain click on the already-active tile resets it to its home URL & title
        store.handleTabClick(fav.id)
        #expect(store.tab(withID: fav.id)?.urlString == "https://example.com")
        #expect(store.tab(withID: fav.id)?.title == "example.com")
        #expect(store.toastMessage == L10n.string("toast.returnedToTile"))

        // Clicking again while already at the home URL does not show the toast again
        store.toastMessage = nil
        store.handleTabClick(fav.id)
        #expect(store.tab(withID: fav.id)?.urlString == "https://example.com")
        #expect(store.toastMessage == nil)

        // Re-clicking an active stock (pinned, non-favorite) tab does not auto-reset
        store.handleTabClick(pinned.id)
        #expect(store.activeTab?.id == pinned.id)
        store.handleTabClick(pinned.id)
        #expect(store.tab(withID: pinned.id)?.urlString == "https://www.apple.com/mac")
        #expect(store.toastMessage == nil)
    }

    @MainActor
    @Test("Folder colors stay deterministic for legacy folders, persist across restarts, and have richer light-mode contrast (#98)")
    func folderColorDeterminismPersistenceAndLightContrast() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-folder-color-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Legacy TabFolder JSON without `color` field must decode and resolve deterministically
        let fixedUUID = try #require(UUID(uuidString: "14BCD658-FC26-474A-A09E-249BC1DF418F"))
        let legacyJSON = """
        {"id":"\(fixedUUID.uuidString)","name":"Github","iconName":"folder","isExpanded":true}
        """
        let decodedLegacy = try JSONDecoder().decode(TabFolder.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.color == nil)
        let expectedDeterministic = FolderAccentColor.deterministicDefault(for: fixedUUID)
        #expect(decodedLegacy.resolvedColor == expectedDeterministic)
        #expect(FolderAccentColor.deterministicDefault(for: fixedUUID) == expectedDeterministic)

        // New folders receive a persisted color and `setFolderColor` persists across restarts
        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let folder = store.createFolder(name: "Work")
        #expect(folder.color != nil)

        store.setFolderColor(id: folder.id, color: .emerald)
        #expect(store.activeSpace.folders.first(where: { $0.id == folder.id })?.color == .emerald)
        store.saveImmediately()

        let reloaded = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let reloadedFolder = reloaded.activeSpace.folders.first(where: { $0.id == folder.id })
        #expect(reloadedFolder?.color == .emerald)
        #expect(reloadedFolder?.resolvedColor == .emerald)

        // Light-mode accents and labels must be meaningfully darker (lower luminance) than dark-mode accents
        for option in FolderAccentColor.allCases {
            #expect(option.lightRGBA.luminance < option.darkRGBA.luminance)
            #expect(option.lightLabelRGBA.luminance < option.lightRGBA.luminance)
            #expect(option.lightLabelRGBA.luminance < 0.42)
        }
    }
}
