import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §6 / §17 / §23(後半) / §24 / §25 からの移行。
// 対応表:
//   "BrowserStore Cmd+D Pin, Folders, Drag Reorder, History, Zoom, Appearance, and Persistence" -> storeComposite()
//   "Space.isPinnedSectionCollapsed hides pinned tabs from orderedVisibleTabs and persists"     -> pinnedSectionCollapse()
//   "Pinned & Favorite tabs reset to home URL on Cmd+W and app restart, launching on empty canvas with Cmd+T CommandBar" -> pinnedFavoriteLifecycle()
//   "New tabs open at the top of their section (Today, Favorites, Pinned, folder) preserving existing order"              -> newTabsOpenAtTopOfSection()
//   "Display hold keeps the previous tab on screen until a newly selected tab's WebView settles its first load"           -> displayHold()
@Suite("BrowserStore", .serialized)
struct BrowserStoreTests {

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
            iconName: "terminal.fill",
            primaryColor: RGBAColor.presets[1].primary,
            secondaryColor: RGBAColor.presets[1].secondary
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
        store.recordHistory(title: "Swift.org", urlString: "https://swift.org")
        store.recordHistory(title: "YouTube", urlString: "https://www.youtube.com/watch?v=123")
        let historyRecorded = store.history.count == 2 && store.history.first?.title == "YouTube"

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
        let favOrder = store.activeSpace.favoriteTabs.map(\.id)
        let favReordered = favOrder == [fav2.id, fav1.id]

        let folderA = store.createFolder(name: "FolderA")
        let folderB = store.createFolder(name: "FolderB")
        store.reorderFolder(folderA.id, onto: folderB.id)
        let rootFolderNames = store.activeSpace.childFolders(of: nil).map(\.name)
        let folderReordered = (rootFolderNames.firstIndex(of: "FolderB") ?? 99) < (rootFolderNames.firstIndex(of: "FolderA") ?? 0)

        // Promote Today tab into Favorite via drop onto fav2
        let todayTab = store.openTab(url: URL(string: "https://c.example")!)
        store.reorderOrMoveTab(todayTab.id, onto: fav2.id)
        let promotedToFavorite = store.activeSpace.favoriteTabs.contains(where: { $0.id == todayTab.id })

        // Persist custom sidebar width
        store.setSidebarWidth(292)

        // Space archiving & restoration
        let archiveTarget = store.createSpace(
            name: "ArchiveMe",
            iconName: "book.fill",
            primaryColor: RGBAColor.presets[0].primary,
            secondaryColor: RGBAColor.presets[0].secondary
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
            && reloaded.history.count == 2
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
            iconName: "pin.fill",
            primaryColor: RGBAColor.presets[0].primary,
            secondaryColor: RGBAColor.presets[0].secondary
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
        if let fIdx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == favTab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[fIdx].urlString = "https://www.youtube.com/watch?v=abc"
            store.spaces[store.activeSpaceIndex].tabs[fIdx].title = "Some Video"
        }
        store.saveImmediately()

        let restarted = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let restartedPinned = restarted.activeSpace.tabs.first(where: { $0.id == pinnedTab.id })
        let restartedFav = restarted.activeSpace.tabs.first(where: { $0.id == favTab.id })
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
            iconName: "arrow.up.to.line",
            primaryColor: RGBAColor.presets[0].primary,
            secondaryColor: RGBAColor.presets[0].secondary
        )

        // Today: each newly opened tab lands above the ones opened before it,
        // and the previously opened tabs keep their order among themselves
        let todayA = store.openTab(url: URL(string: "https://a.example")!)
        let todayB = store.openTab(url: URL(string: "https://b.example")!)
        let todayC = store.openTab(url: URL(string: "https://c.example")!)
        let todayOrderOK = store.activeSpace.todayTabs.map(\.id) == [todayC.id, todayB.id, todayA.id]
        let newTabActiveOK = store.activeTab?.id == todayC.id

        // Favorites: a newly opened favorite enters at the top of the grid
        let favA = store.openTab(url: URL(string: "https://fa.example")!, activate: false, isFavorite: true)
        let favB = store.openTab(url: URL(string: "https://fb.example")!, activate: false, isFavorite: true)
        let favoriteOrderOK = store.activeSpace.favoriteTabs.map(\.id) == [favB.id, favA.id]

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
}
