import AppKit
import ArchCore
import CoreGraphics
import CryptoKit
import Foundation
@preconcurrency import WebKit

@main
struct ArchCheck {
    static func main() async {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                passed += 1
                print("  [PASS] \(name)")
            } else {
                failed += 1
                print("  [FAIL] \(name)")
            }
        }

        print("Running ArchCore verification...")

        // 1. URL Resolution
        check("Explicit https URL", URLResolver.resolve("https://apple.com")?.absoluteString == "https://apple.com")
        check("Domain auto-https", URLResolver.resolve("github.com/apple/swift")?.absoluteString == "https://github.com/apple/swift")
        check("Localhost auto-http", URLResolver.resolve("localhost:3000")?.absoluteString == "http://localhost:3000")
        check("IPv4 auto-http", URLResolver.resolve("127.0.0.1:8080/api")?.absoluteString == "http://127.0.0.1:8080/api")
        let searchURL = URLResolver.resolve("swift webkit browser")
        check("Search query fallback", searchURL?.host == "www.google.com" && searchURL?.path == "/search")
        check("Host normalization strips www", URLResolver.host(for: URL(string: "https://www.example.com/path")) == "example.com")

        // 2. AdBlock Rules & Custom Filters
        var adSettings = AdBlockSettings()
        adSettings.disabledDomains = ["example.com"]
        adSettings.customFilters = """
        ! Comment line
        ||custom-ad.test^
        ##.custom-banner
        news.test##.promo-box
        """
        let compiled = AdBlockEngine.buildRules(from: adSettings)
        check("AdBlock builds >50 rules", compiled.ruleCount > 50)
        check("AdBlock parses global cosmetic filter", compiled.cosmeticSelectors.contains(".custom-banner"))
        check("AdBlock parses domain cosmetic filter", compiled.domainCosmeticSelectors["news.test"]?.contains(".promo-box") == true)
        check("AdBlock parses ||domain^ custom rule", compiled.contentRuleListJSON.contains("custom-ad\\\\.test"))
        check("AdBlock encodes unless-domain whitelist", compiled.contentRuleListJSON.contains("*example.com"))
        check("AdBlock whitelist check active", adSettings.isActive(forHost: "other.com") == true)
        check("AdBlock whitelist check disabled (exact, www, and subdomain)", adSettings.isActive(forHost: "example.com") == false && adSettings.isActive(forHost: "www.example.com") == false && adSettings.isActive(forHost: "sub.example.com") == false)

        // 3. Real WebKit WKContentRuleList compilation check (including YouTube specialized rules)
        let (ruleList, _) = await AdBlockEngine.compileContentRuleList(from: adSettings)
        check("WebKit WKContentRuleListStore compiles rules without error", ruleList != nil)

        let ytScript = AdBlockEngine.cosmeticUserScriptSource(settings: adSettings, compiled: compiled)
        check("AdBlock script includes YouTube json-prune & instant skip", ytScript.contains("adPlacements") && ytScript.contains("ytp-skip-ad-button"))
        check("YouTube AdBlocker avoids idle 120ms polling and uses MutationObserver", !ytScript.contains("setInterval(handleYouTubePlayerAd, 120)") && ytScript.contains("MutationObserver") && ytScript.contains("visibilitychange"))
        check("AdBlock avoids tripping YouTube anti-adblock network canaries", !compiled.contentRuleListJSON.contains("ctier=L") && !compiled.contentRuleListJSON.contains("log_event") && compiled.contentRuleListJSON.contains("*youtube.com"))
        check("YouTube AdBlocker avoids #player-ads honeypot and includes uBO anti-stall hooks", !compiled.contentRuleListJSON.contains("#player-ads") && ytScript.contains("onAbnormalityDetected") && ytScript.contains("onSnackbarMessage") && ytScript.contains("get_watch"))
        check("YouTube AdBlocker collapses parent rich-item/section ad wrappers (Polymer + 2026 Wiz)", ytScript.contains("ytwAdSlotRendererHost") && ytScript.contains("ytdRichItemRendererHighlightBorder") && ytScript.contains("ytd-rich-section-renderer:not(:has(ytd-rich-shelf-renderer))"))

        // 4. Dark Mode CSS & Per-Site Overrides
        var darkSettings = DarkModeSettings()
        darkSettings.global.isEnabled = true
        darkSettings.global.brightness = 110
        darkSettings.global.contrast = 95
        darkSettings.global.sepia = 15
        darkSettings.global.grayscale = 10
        darkSettings.global.customCSS = "a { color: #8ab4f8 !important; }"

        let css = DarkModeEngine.buildCSS(for: darkSettings.global)
        check("DarkMode CSS contains invert filter", css.contains("invert("))
        check("DarkMode CSS applies contrast slider", css.contains("contrast(0.95)"))
        check("DarkMode CSS applies sepia slider", css.contains("sepia(0.15)"))
        check("DarkMode CSS applies grayscale slider", css.contains("grayscale(0.10)"))
        check("DarkMode CSS appends custom CSS", css.contains("a { color: #8ab4f8 !important; }"))

        var override = darkSettings.global
        override.isEnabled = false
        darkSettings.siteOverrides["dark-native.example"] = override
        check("DarkMode site override disables site", darkSettings.effectiveConfig(forHost: "dark-native.example").isEnabled == false)
        check("DarkMode global stays active for other sites", darkSettings.effectiveConfig(forHost: "light.example").isEnabled == true)
        check("DarkMode disabled site emits empty CSS", DarkModeEngine.buildCSS(for: override).isEmpty)

        // 5. DRM Service Detection
        check("DRM detects Netflix", MediaCompatibility.detectDRMService(for: URL(string: "https://www.netflix.com/watch/123"))?.serviceName == "Netflix")
        check("DRM detects Amazon Prime Video path", MediaCompatibility.detectDRMService(for: URL(string: "https://www.amazon.co.jp/gp/video/detail/B001"))?.serviceName == "Amazon Prime Video")
        check("DRM ignores normal Amazon shopping", MediaCompatibility.detectDRMService(for: URL(string: "https://www.amazon.co.jp/dp/B001")) == nil)
        check("DRM ignores normal websites", MediaCompatibility.detectDRMService(for: URL(string: "https://github.com")) == nil)

        // 6. BrowserStore Spaces, Cmd+D Pinning, Folders, Sleep-on-close, and Persistence
        let storeOK = await MainActor.run { () -> Bool in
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
            let fav1 = store.openTab(url: URL(string: "https://a.example")!, isFavorite: true)
            let fav2 = store.openTab(url: URL(string: "https://b.example")!, isFavorite: true)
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
            return initialCount >= 2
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
        }
        check("BrowserStore Cmd+D Pin, Folders, Drag Reorder, History, Zoom, Appearance, and Persistence", storeOK)

        // 7. Favicon HTML <link rel="icon"> discovery & alpha-preserving monochrome tinting
        let sampleHTML = """
        <html><head>
          <link rel="icon" type="image/png" href="/legacy.png">
          <link rel="icon" type="image/svg+xml" media="(prefers-color-scheme: light)" href="/favicon-light.svg">
          <link rel="icon" type="image/svg+xml" media="(prefers-color-scheme: dark)" href="/favicon-dark.svg">
        </head></html>
        """
        let darkCandidates = FaviconImageProcessor.extractIconURLs(
            fromHTML: sampleHTML,
            baseURL: URL(string: "https://github.com")!,
            isDarkBackground: true
        )
        check("Favicon HTML extractor prioritizes dark SVG icon", darkCandidates.first?.absoluteString == "https://github.com/favicon-dark.svg")

        let faviconOK: Bool = {
            // Transparent canvas with dark monochrome circle (like GitHub's favicon.svg)
            let size = NSSize(width: 64, height: 64)
            let img = NSImage(size: size)
            img.lockFocus()
            NSColor.clear.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            NSColor(srgbRed: 0.14, green: 0.16, blue: 0.18, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
            img.unlockFocus()

            let adapted = FaviconImageProcessor.adapt(img, isDarkBackground: true)
            var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
            guard let cg = adapted.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let data = cg.dataProvider?.data as Data? else {
                return false
            }
            let bytesPerRow = cg.bytesPerRow
            let cornerAlpha = data[3]
            let centerOffset = 32 * bytesPerRow + 32 * 4
            let centerR = data[centerOffset]
            let centerA = data[centerOffset + 3]
            return cornerAlpha < 10 && centerR > 230 && centerA > 230
        }()
        check("FaviconImageProcessor cleanly tints transparent dark monochrome icon to white", faviconOK)

        // 8. Legacy AppearanceSettings (120% scale) migrates cleanly to new 100% baseline + 15pt font
        let legacyJSON = #"{"sidebarFontSize":14.0,"uiScale":1.2,"favoriteColumns":2,"bezelThickness":6.0}"#
        let migratedAppearance = try? JSONDecoder().decode(AppearanceSettings.self, from: Data(legacyJSON.utf8))
        check(
            "AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default",
            migratedAppearance?.uiScale == 1.0 && migratedAppearance?.sidebarFontSize == 15.0
        )

        // 9. OverlayScrollbarEngine generates floating Shadow DOM scrollbar & cleanup script
        let enabledSB = OverlayScrollbarEngine.scriptSource(isEnabled: true)
        let disabledSB = OverlayScrollbarEngine.scriptSource(isEnabled: false)
        check(
            "OverlayScrollbarEngine emits Shadow DOM overlay and cleanup scripts",
            enabledSB.contains("attachShadow") && enabledSB.contains("scrollbar-width: none") && disabledSB.contains("remove()")
        )

        // 9b. WebFontEngine generates crisp Zen/Arc smoothing, sanitized custom font family CSS, and cleanup script
        let crispWebFont = WebFontEngine.scriptSource(config: WebFontConfig(rendering: .crisp, fontFamily: ""))
        let customWebFont = WebFontEngine.cssSource(for: WebFontConfig(rendering: .crisp, fontFamily: "Inter\"; body{color:red}"))
        let systemWebFont = WebFontEngine.scriptSource(config: WebFontConfig(rendering: .system, fontFamily: ""))
        check(
            "WebFontEngine emits crisp antialiasing, sanitizes custom font families, and removes style on system default",
            crispWebFont.contains("-webkit-font-smoothing: antialiased")
                && customWebFont.contains("\"Inter bodycolor:red\"")
                && !customWebFont.contains("color:red}")
                && systemWebFont.contains("remove()")
                && migratedAppearance?.uiFontWeight == .regular
                && migratedAppearance?.webFontRendering == .crisp
        )

        // 10. On-device language detection & DOM translation patch generation
        let enDetected = PageTranslationEngine.detectLanguageCode(from: [
            ExtractedTextSegment(id: "0", text: "Welcome to the Swift programming language documentation for macOS.")
        ])
        let jaDetected = PageTranslationEngine.detectLanguageCode(from: [
            ExtractedTextSegment(id: "0", text: "これはmacOS向けのネイティブブラウザアプリケーションです。")
        ])
        let patchJS = PageTranslationEngine.applyTranslationsJS([(id: "0", translated: "こんにちは")])
        check(
            "PageTranslationEngine detects languages locally and builds DOM patch JS",
            enDetected == "en" && jaDetected == "ja" && patchJS.contains("こんにちは")
        )

        var trSettings = TranslationSettings(targetLanguage: "ja", behavior: .prompt)
        trSettings.setRule(.alwaysTranslate, forHost: "news.ycombinator.com")
        trSettings.setRule(.neverTranslate, forHost: "github.com")
        check(
            "TranslationSettings enforces per-site Always/Never overrides over default behavior",
            trSettings.effectiveBehavior(forHost: "news.ycombinator.com") == .autoTranslate
                && trSettings.effectiveBehavior(forHost: "github.com") == .off
                && trSettings.effectiveBehavior(forHost: "example.com") == .prompt
        )

        // 11. PowerSettings persistence & idle background tab auto-sleep
        let powerOK = await Task { @MainActor () async -> Bool in
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-power-\(UUID().uuidString)", isDirectory: true)
            let tempURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
            store.updatePowerSettings {
                $0.autoSleepIdleTabs = true
                $0.idleSleepMinutes = 10
                $0.pauseMediaInBackgroundTabs = true
                $0.sleepHiddenSpacesOnSwitch = true
            }

            let tab1 = store.openTab(url: URL(string: "https://example.com")!)
            _ = store.ensureManagedTab(for: tab1, in: store.activeSpace)
            let tab2 = store.openTab(url: URL(string: "https://swift.org")!)
            _ = store.ensureManagedTab(for: tab2, in: store.activeSpace)
            store.selectTab(tab2.id)

            // Backdate tab1 so it exceeds the 10-minute idle threshold while tab2 stays active
            let sIdx = store.activeSpaceIndex
            if let t1Idx = store.spaces[sIdx].tabs.firstIndex(where: { $0.id == tab1.id }) {
                store.spaces[sIdx].tabs[t1Idx].lastAccessedAt = Date().addingTimeInterval(-15 * 60)
            }

            let slept = await store.sleepIdleBackgroundTabs(now: Date(), respectPlayingMedia: false)
            let tab1Slept = !store.isTabLoaded(tab1.id)
            let tab2Kept = store.isTabLoaded(tab2.id)

            store.saveImmediately()
            let reloaded = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
            return slept == 1
                && tab1Slept
                && tab2Kept
                && reloaded.powerSettings.idleSleepMinutes == 10
                && reloaded.powerSettings.pauseMediaInBackgroundTabs == true
                && reloaded.powerSettings.sleepHiddenSpacesOnSwitch == true
        }.value
        check("PowerSettings persists and auto-sleeps idle background tabs without affecting active tab", powerOK)

        // 11b. PowerSettings backward compatibility: state.json written before quitOnSystemSleep existed must still decode
        let legacyPowerOK: Bool = {
            let legacy = #"{"autoSleepIdleTabs":false,"idleSleepMinutes":15,"pauseMediaInBackgroundTabs":true,"sleepHiddenSpacesOnSwitch":true}"#
            guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else { return false }
            return decoded.quitOnSystemSleep == true
                && decoded.autoSleepIdleTabs == false
                && decoded.idleSleepMinutes == 15
                && decoded.pauseMediaInBackgroundTabs == true
                && decoded.sleepHiddenSpacesOnSwitch == true
        }()
        check("PowerSettings decodes legacy JSON without quitOnSystemSleep, defaulting it on", legacyPowerOK)

        // 11c. PowerSettings backward compatibility for behaviorLogEnabled (added after quitOnSystemSleep)
        let legacyBehaviorLogOK: Bool = {
            let legacy = #"{"autoSleepIdleTabs":true,"idleSleepMinutes":20,"pauseMediaInBackgroundTabs":false,"sleepHiddenSpacesOnSwitch":false,"quitOnSystemSleep":false}"#
            guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else { return false }
            return decoded.behaviorLogEnabled == true && decoded.quitOnSystemSleep == false
        }()
        check("PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on", legacyBehaviorLogOK)

        // 11d. BehaviorLogger appends one decodable JSONL event per line to a dated file
        let behaviorLogOK = await Task { @MainActor () async -> Bool in
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-behaviorlog-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let logger = BehaviorLogger(directory: tempDir)
            let tabID = UUID()
            logger.log(kind: "navigation", tabID: tabID, url: "https://example.com", title: "Example", detail: "typed")
            logger.close()
            guard let files = try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil),
                  files.count == 1,
                  files[0].lastPathComponent.hasPrefix("behavior-"),
                  files[0].pathExtension == "jsonl",
                  let text = try? String(contentsOf: files[0], encoding: .utf8) else { return false }
            let lines = text.split(separator: "\n")
            guard lines.count == 1,
                  let event = try? JSONDecoder().decode(BehaviorLogEvent.self, from: Data(lines[0].utf8)) else { return false }
            return event.kind == "navigation"
                && event.tab == tabID.uuidString
                && event.url == "https://example.com"
                && event.epoch > 0
                && !event.ts.isEmpty
        }.value
        check("BehaviorLogger appends a decodable JSONL event with ISO + epoch timestamps", behaviorLogOK)

        // 11e. Last-window-close: all loaded tabs are stopped in place (never unloaded),
        // and the next window appearance clears the stopped state so the visible tab resumes
        let windowCloseOK = await Task { @MainActor () -> Bool in
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-winclose-\(UUID().uuidString)", isDirectory: true)
            let tempURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
            let tab = store.openTab(url: URL(string: "https://example.com")!)
            _ = store.ensureManagedTab(for: tab, in: store.activeSpace)
            guard store.isTabLoaded(tab.id), store.openMainWindowCount == 0, !store.stoppedTabsForWindowClose else { return false }

            store.handleMainWindowAppeared()
            let countedOne = store.openMainWindowCount == 1 && !store.stoppedTabsForWindowClose
            store.handleMainWindowDisappeared()
            // Stopped, but the WebView must stay loaded: closing a window is not an unload.
            let stoppedInPlace = store.openMainWindowCount == 0 && store.stoppedTabsForWindowClose && store.isTabLoaded(tab.id)
            // A duplicate disappearance (view teardown noise) must not re-stop or corrupt the count.
            store.handleMainWindowDisappeared()
            let idempotent = store.openMainWindowCount == 0 && store.stoppedTabsForWindowClose && store.isTabLoaded(tab.id)
            // App activation alone (e.g. Cmd+Tab back to Arch) opens no window, so it
            // must not lift the window-close stop; only a window appearance may resume.
            store.handleAppDidBecomeActive()
            let activationDidNotResume = store.openMainWindowCount == 0 && store.stoppedTabsForWindowClose && store.isTabLoaded(tab.id)
            store.handleMainWindowAppeared()
            let resumed = store.openMainWindowCount == 1 && !store.stoppedTabsForWindowClose && store.isTabLoaded(tab.id)
            return countedOne && stoppedInPlace && idempotent && activationDidNotResume && resumed
        }.value
        check("Closing the last window stops all tabs in place and the next window appearance resumes", windowCloseOK)

        // 11f. BehaviorLogReader lists day files and parses events newest-first,
        // skipping corrupt lines instead of failing the whole day
        let behaviorLogReaderOK: Bool = {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-behaviorlog-reader-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            do {
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            } catch { return false }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let older = BehaviorLogEvent(ts: "2026-12-20T10:00:00.000+09:00", epoch: 1_766_286_000, kind: "tabOpened", title: "Older")
            let newer = BehaviorLogEvent(ts: "2026-12-20T11:00:00.000+09:00", epoch: 1_766_289_600, kind: "navigation", url: "https://example.com", detail: "typed")
            guard let olderData = try? encoder.encode(older),
                  let newerData = try? encoder.encode(newer) else { return false }
            // File order is oldest-first on disk, with a corrupt line and a blank
            // line mixed in; the reader must return both events newest-first.
            let text = String(decoding: olderData, as: UTF8.self)
                + "\n{this is not json}\n\n"
                + String(decoding: newerData, as: UTF8.self) + "\n"
            let fileURL = BehaviorLogReader.fileURL(in: tempDir, dayStamp: "2026-12-20")
            guard (try? text.write(to: fileURL, atomically: true, encoding: .utf8)) != nil else { return false }
            // An unrelated file in the same folder must not be listed as a log day.
            guard (try? "x".write(to: tempDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)) != nil else { return false }

            let stamps = BehaviorLogReader.availableDayStamps(in: tempDir)
            let events = BehaviorLogReader.events(in: tempDir, dayStamp: "2026-12-20")
            let missingDay = BehaviorLogReader.events(in: tempDir, dayStamp: "1999-01-01")
            return stamps == ["2026-12-20"]
                && events.count == 2
                && events[0].kind == "navigation"
                && events[1].kind == "tabOpened"
                && missingDay.isEmpty
        }()
        check("BehaviorLogReader lists days and parses events newest-first, skipping corrupt lines", behaviorLogReaderOK)

        // 12. Phase A rendering pipeline checks: opaque WebView/host layer, hardware cornerCurve, Equatable container, folder icon cache
        let pipelineOK = await MainActor.run { () -> Bool in
            let host = OpaqueWebHostNSView(cornerRadius: 8)
            let hostOpaque = host.isOpaque
                && host.layer?.isOpaque == true
                && host.layer?.cornerRadius == 8
                && host.layer?.cornerCurve == .continuous
                && host.layer?.masksToBounds == true

            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-phase-a-\(UUID().uuidString)", isDirectory: true)
            let tempURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
            let tab = store.openTab(url: URL(string: "https://example.com")!)
            let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
            let webViewOpaque = managed.webView.isOpaque

            let c1 = WebViewContainer(managedTab: managed, cornerRadius: 8)
            let c2 = WebViewContainer(managedTab: managed, cornerRadius: 8)
            let c3 = WebViewContainer(managedTab: managed, cornerRadius: 0)
            let equatableOK = (c1 == c2) && (c1 != c3)

            let img1 = ArcFolderIconCache.shared.image(isOpen: false, size: 20)
            let img2 = ArcFolderIconCache.shared.image(isOpen: false, size: 20)
            let cacheOK = (img1 === img2) && img1.size.width == 20

            return hostOpaque && webViewOpaque && equatableOK && cacheOK
        }
        check("Phase A rendering pipeline: opaque WebView + CALayer continuous corners + Equatable container + cached folder icon", pipelineOK)

        // 13. Phase B isolated WebKitSPI runtime probe, Crash-Loop Safe Mode watchdog, and ExperimentalEngineSettings persistence
        let (coreSPIsPresent, safeModeOK, spiSettingsOK) = await MainActor.run { () -> (Bool, Bool, Bool) in
            let probe = WebKitSPI.probeAllCapabilities()
            let availableSymbols = Set(probe.filter(\.isAvailable).map(\.symbol))
            let coreSPIsPresent = availableSymbols.contains("_setHiddenPageDOMTimerThrottlingAutoIncreases:")
                && availableSymbols.contains("_suspendPage:")
                && availableSymbols.contains("_resumePage:")
                && availableSymbols.contains("_pauseAllAnimationsWithCompletionHandler:")
                && availableSymbols.contains("ShouldTakeNearSuspendedAssertions")
                && availableSymbols.contains("ForceWebGLUsesLowPower")
                && availableSymbols.contains("_setResourceUsageOverlayVisible:")
                && availableSymbols.contains("_setCompositingBordersVisible:")

            // Verify Crash-Loop Safe Mode watchdog triggers after 2 consecutive incomplete launches and clears on reset
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-phase-b-\(UUID().uuidString)", isDirectory: true)
            let sentinelURL = tempDir.appendingPathComponent("spi_boot_sentinel.json")
            let stateURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let guardObj = SPISafeModeGuard.shared
            guardObj.beginLaunchSession(sentinelURL: sentinelURL, forceSafeMode: false, stabilityDelaySeconds: 0, crashThreshold: 2)
            let boot1Normal = !guardObj.isSafeModeActive
            guardObj.beginLaunchSession(sentinelURL: sentinelURL, forceSafeMode: false, stabilityDelaySeconds: 0, crashThreshold: 2)
            let boot2Normal = !guardObj.isSafeModeActive
            guardObj.beginLaunchSession(sentinelURL: sentinelURL, forceSafeMode: false, stabilityDelaySeconds: 0, crashThreshold: 2)
            let boot3SafeMode = guardObj.isSafeModeActive
            guardObj.resetSafeMode()
            let clearedOK = !guardObj.isSafeModeActive

            // Verify ExperimentalEngineSettings persistence & live application to WKWebView
            let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            store.updateExperimentalSettings {
                $0.inactiveSchedulingPolicy = .throttle
                $0.enableDeepPageSuspend = true
                $0.prefer60FPS = false
                $0.showResourceUsageOverlay = true
            }
            let tab = store.openTab(url: URL(string: "https://example.com")!)
            let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
            let diag = managed.spiDiagnostics()
            let prefApplied = managed.webView.configuration.preferences.inactiveSchedulingPolicy == .throttle

            store.saveImmediately()
            let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            let persistedOK = reloaded.experimentalSettings.inactiveSchedulingPolicy == .throttle
                && reloaded.experimentalSettings.enableDeepPageSuspend == true
                && reloaded.experimentalSettings.prefer60FPS == false
                && reloaded.experimentalSettings.showResourceUsageOverlay == true

            return (
                coreSPIsPresent,
                boot1Normal && boot2Normal && boot3SafeMode && clearedOK,
                prefApplied && persistedOK && diag.webProcessPID >= 0
            )
        }
        check("Phase B WebKitSPI runtime probe detects all core macOS 15 SPIs & _WKFeatures", coreSPIsPresent)
        check("Phase B Crash-Loop Safe Mode watchdog engages after 2 incomplete boots and resets cleanly", safeModeOK)
        check("Phase B ExperimentalEngineSettings applies to WKWebView and persists cleanly", spiSettingsOK)

        // 14. Bitwarden Passkey WebAuthn P-256 create + assertion signature verification & RFC 6238 TOTP
        let (webAuthnOK, totpOK, bwModelOK) = { () -> (Bool, Bool, Bool) in
            let createReq = WebAuthnCreateRequest(
                id: "req-create-1",
                tabID: UUID(),
                origin: "https://github.com",
                rpId: "github.com",
                rpName: "GitHub",
                challengeBase64URL: Data("test-challenge-create".utf8).base64URLEncodedString(),
                userIdBase64URL: Data("user-123".utf8).base64URLEncodedString(),
                userName: "tau@example.com",
                userDisplayName: "Tau"
            )
            let webAuthnPassed: Bool = {
                guard let reg = try? WebAuthnBridge.createPasskey(for: createReq) else { return false }
                let getReq = WebAuthnGetRequest(
                    id: "req-get-1",
                    tabID: createReq.tabID,
                    origin: "https://github.com",
                    rpId: "github.com",
                    challengeBase64URL: Data("test-challenge-get".utf8).base64URLEncodedString(),
                    allowCredentialIDs: [reg.credentialIDBase64URL]
                )
                guard let assertion = try? WebAuthnBridge.signAssertion(for: getReq, credential: reg.bitwardenCredential),
                      let payloadData = assertion.responsePayloadJSON.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
                      let resp = json["response"] as? [String: Any],
                      let sigB64 = resp["signature"] as? String,
                      let authB64 = resp["authenticatorData"] as? String,
                      let clientB64 = resp["clientDataJSON"] as? String,
                      let sigData = Data(base64URLEncoded: sigB64),
                      let authData = Data(base64URLEncoded: authB64),
                      let clientData = Data(base64URLEncoded: clientB64),
                      let pkcs8 = Data(base64URLEncoded: reg.bitwardenCredential.keyValue),
                      let privKey = try? CryptoKit.P256.Signing.PrivateKey(derRepresentation: pkcs8),
                      let ecdsaSig = try? CryptoKit.P256.Signing.ECDSASignature(derRepresentation: sigData) else {
                    return false
                }
                var signedBlob = authData
                signedBlob.append(Data(CryptoKit.SHA256.hash(data: clientData)))
                return privKey.publicKey.isValidSignature(ecdsaSig, for: signedBlob)
                    && reg.bitwardenCredential.rpId == "github.com"
                    && reg.bitwardenCredential.keyCurve == "P-256"
            }()

            // RFC 6238 official SHA-1 test vector: secret "12345678901234567890" (Base32 GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ) at t=59 => 287082 (6 digits)
            let totpCode = TOTPGenerator.generate(
                from: "otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=6&period=30",
                now: Date(timeIntervalSince1970: 59)
            )
            let totpPassed = (totpCode?.digits == "287082")

            let item = BitwardenVaultItem(
                id: "item-1",
                name: "GitHub",
                login: BitwardenLogin(uris: [BitwardenURI(uri: "https://github.com/login")], username: "tau")
            )
            let matchPassed = item.matchesHost("github.com")
                && item.matchesHost("gist.github.com")
                && !item.matchesHost("gitlab.com")

            return (webAuthnPassed, totpPassed, matchPassed)
        }()
        check("WebAuthnBridge generates valid Bitwarden PKCS#8 P-256 Passkey & cryptographically verifiable assertion", webAuthnOK)
        check("TOTPGenerator matches RFC 6238 test vector", totpOK)
        check("BitwardenVaultItem domain & subdomain host matching works accurately", bwModelOK)

        // 15. SecureClipboard concealed & transient pasteboard markers + key.fill SF Symbol validity
        let clipboardOK = await MainActor.run { () -> Bool in
            let pb = NSPasteboard.general
            let prev = pb.string(forType: .string)
            SecureClipboard.copySecret("test-secret-xyz", clearAfterSeconds: 0)
            let types = pb.types ?? []
            let hasConcealed = types.contains(SecureClipboard.concealedType)
            let hasTransient = types.contains(SecureClipboard.transientType)
            let readBack = pb.string(forType: .string) == "test-secret-xyz"
            pb.clearContents()
            if let prev { pb.setString(prev, forType: .string) }
            let keyIconExists = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil) != nil
            return hasConcealed && hasTransient && readBack && keyIconExists
        }
        check("SecureClipboard sets ConcealedType/TransientType pasteboard flags and key.fill SF Symbol exists", clipboardOK)

        // 16. DarkModeActivation Auto (Follow System) CSS generation & legacy JSON migration
        let darkAutoOK: Bool = {
            let autoCfg = DarkModeSiteConfig(activation: .auto, strategy: .dynamic)
            let autoCSS = DarkModeEngine.buildCSS(for: autoCfg)
            let hasMediaQuery = autoCSS.contains("@media (prefers-color-scheme: dark)")
            let activeDark = autoCfg.isActive(systemIsDark: true) == true
            let inactiveLight = autoCfg.isActive(systemIsDark: false) == false

            let legacyJSON = #"{"isEnabled":true,"strategy":"Dynamic","brightness":95,"contrast":105,"sepia":0,"grayscale":0,"customCSS":""}"#
            let migrated = try? JSONDecoder().decode(DarkModeSiteConfig.self, from: Data(legacyJSON.utf8))
            let migratedOK = migrated?.activation == .on && migrated?.brightness == 95

            return hasMediaQuery && activeDark && inactiveLight && migratedOK
        }()
        check("DarkModeActivation.auto wraps CSS in prefers-color-scheme:dark and migrates legacy JSON", darkAutoOK)

        // 17. Space collapsible Pinned section persistence & orderedVisibleTabs filtering
        let spaceCollapseOK = await MainActor.run { () -> Bool in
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
            return visibleBefore.contains(pinnedTab.id)
                && !visibleAfter.contains(pinnedTab.id)
                && visibleAfter.contains(todayTab.id)
                && reloaded.activeSpace.isPinnedSectionCollapsed == true
        }
        check("Space.isPinnedSectionCollapsed hides pinned tabs from orderedVisibleTabs and persists", spaceCollapseOK)

        // 18. Isolated WKContentWorld.defaultClient stealth check & suspended WKWebView reload safety
        let (stealthOK, suspendedReloadOK) = await Task { @MainActor () -> (Bool, Bool) in
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-stealth-\(UUID().uuidString)", isDirectory: true)
            let stateURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            let tab = BrowserTab(title: "Stealth Test", urlString: "")
            store.spaces[store.activeSpaceIndex].tabs.append(tab)
            let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
            var didFinish = false
            managed.onDidFinishLoad = { _, _ in didFinish = true }
            managed.webView.loadHTMLString("<html><body><input type='email'><input type='password'></body></html>", baseURL: URL(string: "https://accounts.google.com"))
            let deadline = Date().addingTimeInterval(2.0)
            while !didFinish && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }

            let pageProbe = try? await managed.evaluateJSInPageWorld(
                "JSON.stringify({ webkit: typeof window.webkit, archGlobals: Object.keys(window).filter(k => k.startsWith('__arch')).length, customUA: navigator.userAgent })"
            )
            let stealth = (pageProbe?.contains("\"webkit\":\"undefined\"") == true)
                && (pageProbe?.contains("\"archGlobals\":0") == true)
                && (pageProbe?.contains("Safari/605.1.15") == true)
                && (managed.webView.customUserAgent ?? "").isEmpty
            if !stealth {
                print("    [DEBUG] pageProbe = \(pageProbe ?? "nil")")
            }

            // Suspend page and ensure ManagedWebTab.reload() resumes cleanly instead of throwing NSInternalInconsistencyException
            let didSuspend = await WebKitSPI.suspendPage(managed.webView)
            managed.reload()
            try? await Task.sleep(for: .milliseconds(250))
            let resumed = !WebKitSPI.isPageSuspended(managed.webView)
            return (stealth, didSuspend && resumed)
        }.value
        check("ManagedWebTab hides window.webkit & __arch* globals from .page world with native Safari UA", stealthOK)
        check("ManagedWebTab.reload() safely resumes a suspended WKWebView instead of crashing", suspendedReloadOK)

        // 19. Favicon dominant accent color extraction (YouTube-style red vs monochrome nil) & login form presence detection
        let (accentColorOK, loginDetectOK) = await Task { @MainActor () -> (Bool, Bool) in
            // Build a 32x32 red tile (YouTube-like) and a 32x32 monochrome dark glyph
            func makeTestImage(color: NSColor) -> NSImage {
                let img = NSImage(size: NSSize(width: 32, height: 32))
                img.lockFocus()
                NSColor.clear.setFill()
                NSRect(x: 0, y: 0, width: 32, height: 32).fill()
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: 6, y: 8, width: 20, height: 16), xRadius: 4, yRadius: 4).fill()
                img.unlockFocus()
                return img
            }
            let redAccent = FaviconImageProcessor.dominantAccentColor(
                from: makeTestImage(color: NSColor(srgbRed: 1.0, green: 0.05, blue: 0.05, alpha: 1.0)),
                isDarkBackground: true
            )
            let monoAccent = FaviconImageProcessor.dominantAccentColor(
                from: makeTestImage(color: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)),
                isDarkBackground: true
            )
            let accentOK = (redAccent != nil) && (monoAccent == nil)

            // Verify contextual login-input detection in WKContentWorld.defaultClient
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-login-detect-\(UUID().uuidString)", isDirectory: true)
            let stateURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            let tab = BrowserTab(title: "Login Test", urlString: "")
            store.spaces[store.activeSpaceIndex].tabs.append(tab)
            let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
            managed.webView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            managed.webView.loadHTMLString(
                "<html><body><form><input type='email' autocomplete='username' style='width:200px;height:30px'><input type='password' style='width:200px;height:30px'></form></body></html>",
                baseURL: URL(string: "https://example.com/login")
            )
            let deadline = Date().addingTimeInterval(2.5)
            while !managed.runtime.hasLoginInput && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let detectedLogin = managed.runtime.hasLoginInput

            // Navigate to a non-login page and verify hasLoginInput resets to false
            managed.webView.loadHTMLString(
                "<html><body><h1>Article</h1><p>Just reading news.</p></body></html>",
                baseURL: URL(string: "https://example.com/article")
            )
            let deadline2 = Date().addingTimeInterval(1.5)
            while managed.runtime.hasLoginInput && Date() < deadline2 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let clearedOnArticle = !managed.runtime.hasLoginInput

            return (accentOK, detectedLogin && clearedOnArticle)
        }.value
        check("FaviconImageProcessor extracts dominant accent color for colorful icons and returns nil for monochrome", accentColorOK)
        check("ManagedWebTab detects login/password inputs dynamically for contextual URL bar Key icon", loginDetectOK)

        // 20. ObjC exception firewall, _suspendPage: deep-suspend torture test (selectTab/DarkMode/Media/Zoom/rapid races), & pure loadedActiveManagedTab
        let (objcFirewallOK, deepSuspendTortureOK, pureBodyAndPopoverDismissOK) = await Task { @MainActor () -> (Bool, Bool, Bool) in
            let caughtExceptionCleanly = !WebKitSPI.performSafely("testException") {
                NSException(name: .internalInconsistencyException, reason: "Simulated WKWebView suspended exception", userInfo: nil).raise()
            }

            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-deep-suspend-\(UUID().uuidString)", isDirectory: true)
            let stateURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            store.updateExperimentalSettings {
                $0.masterSPIEnabled = true
                $0.enableDeepPageSuspend = true
                $0.enableBackgroundAnimationFreeze = true
            }
            store.updatePowerSettings {
                $0.pauseMediaInBackgroundTabs = true
            }

            // Pure `loadedActiveManagedTab` must NOT instantiate WKWebView or mutate `loadedTabIDs` during View.body reads
            let tabA = store.openTab(url: URL(string: "https://a.example")!, activate: true)
            let pureBeforeLoad = (store.loadedActiveManagedTab == nil) && !store.isTabLoaded(tabA.id)
            store.ensureActiveTabLoaded()
            let loadedAfterHook = (store.loadedActiveManagedTab != nil) && store.isTabLoaded(tabA.id)

            guard let managedA = store.loadedActiveManagedTab else {
                return (caughtExceptionCleanly, false, false)
            }
            let tabB = store.openTab(url: URL(string: "https://b.example")!, activate: false)
            let managedB = store.ensureManagedTab(for: tabB, in: store.activeSpace)

            var finishA = false
            var finishB = false
            managedA.onDidFinishLoad = { _, _ in finishA = true }
            managedB.onDidFinishLoad = { _, _ in finishB = true }
            managedA.webView.loadHTMLString("<html><head><title>TabA</title></head><body>Hello A</body></html>", baseURL: URL(string: "https://a.example"))
            managedB.webView.loadHTMLString("<html><head><title>TabB</title></head><body>Hello B</body></html>", baseURL: URL(string: "https://b.example"))
            let loadDeadline = Date().addingTimeInterval(2.5)
            while (!finishA || !finishB) && Date() < loadDeadline {
                try? await Task.sleep(for: .milliseconds(40))
            }

            // Open transient popovers and verify switching tabs automatically closes them (preventing orphaned NSPopovers)
            store.isTranslationPopoverPresented = true
            store.isSiteControlPresented = true
            store.selectTab(tabB.id)
            let popoversDismissed = !store.isTranslationPopoverPresented && !store.isSiteControlPresented

            // Wait for Tab A's _suspendPage: transition to complete
            let suspendDeadline = Date().addingTimeInterval(2.0)
            while !WebKitSPI.isPageSuspended(managedA.webView) && Date() < suspendDeadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            let tabASuspended = WebKitSPI.isPageSuspended(managedA.webView)

            // Exercise every operation that previously threw NSInternalInconsistencyException ("The WKWebView is suspended")
            store.updateDarkModeGlobal { $0.activation = .on }
            store.updateAppearance {
                $0.useOverlayScrollbars = false
                $0.defaultPageZoom = 1.15
            }
            managedA.stopLoading()
            let mediaWhileSuspended = await managedA.isMediaPlaying()
            let passiveJSWhileSuspended = try? await managedA.evaluateJSInClientWorld("document.title", wakeIfSuspended: false)
            let stayedSuspendedInBackground = WebKitSPI.isPageSuspended(managedA.webView)
                && !mediaWhileSuspended
                && (passiveJSWhileSuspended == nil)

            // Rapid tab bounce (A -> B -> A) + app activation while _suspendPage: / _resumePage: transitions are in flight
            store.selectTab(tabA.id)
            store.selectTab(tabB.id)
            store.selectTab(tabA.id)
            store.handleAppDidBecomeActive()

            let resumeDeadline = Date().addingTimeInterval(2.0)
            while WebKitSPI.isPageSuspended(managedA.webView) && Date() < resumeDeadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            // Allow queued deferred actions (darkMode, pageZoom, mediaPlaybackSuspended) to flush
            try? await Task.sleep(for: .milliseconds(80))

            let resumedCleanly = !WebKitSPI.isPageSuspended(managedA.webView)
            let deferredZoomApplied = abs(managedA.webView.pageZoom - 1.15) < 0.001
            let darkStylePresent = (try? await managedA.evaluateJSInClientWorld(
                "String(document.getElementById('\(DarkModeEngine.styleElementID)') !== null)"
            )) == "true"

            return (
                caughtExceptionCleanly,
                tabASuspended && stayedSuspendedInBackground && resumedCleanly && deferredZoomApplied && darkStylePresent,
                pureBeforeLoad && loadedAfterHook && popoversDismissed
            )
        }.value
        check("ObjC exception firewall traps NSInternalInconsistencyException without unwinding Swift frames", objcFirewallOK)
        check("Deep Page Suspend (_suspendPage:) handles DarkMode, Media, Zoom, JS, and rapid tab switches with zero exceptions", deepSuspendTortureOK)
        check("loadedActiveManagedTab avoids View.body state mutations and tab switches dismiss transient popovers", pureBodyAndPopoverDismissOK)

        // 21. Real WKWebView YouTube 2026 Wiz + Polymer hollow-card layout detector & 3-layer ad-collapsing regression test
        let (detectorCatchesHollowCards, fullAdBlockCollapsesCleanly, feedJSONPrunedOK) = await runYouTubeHollowCardRegressionSuite()
        check("YouTubeLayoutAudit detector catches hollow HighlightBorder/ytwAdSlot placeholder boxes & column holes", detectorCatchesHollowCards)
        check("AdBlockEngine collapses 2026 Wiz (.ytwAdSlotRendererHost / HighlightBorder) & Polymer ad cards without gaps", fullAdBlockCollapsesCleanly)
        check("AdBlockEngine strips feed adSlotRenderer/statementBannerRenderer items from ytInitialData & JSON.parse", feedJSONPrunedOK)

        // 22. Refactored AdBlock stealth cosmetic engine (zero data-arch-* DOM leakage, malformed selector resilience, disabled domain custom filter suppression, & YouTube custom :has() filters)
        let refactoredAdBlockOK = await runRefactoredAdBlockStealthAndResilienceCheck()
        check("Refactored AdBlock hides ads without data-arch-* DOM attributes, tolerates malformed selectors, and supports custom YouTube :has() rules", refactoredAdBlockOK)

        // 23. Favicon persistence across restarts & cross-host redirect guard (Gmail-style auth redirects)
        let (redirectGuardOK, faviconDiskPersistOK, tabFaviconPersistOK) = await Task { @MainActor () -> (Bool, Bool, Bool) in
            let rejectAuthRedirect = !FaviconCache.shouldAcceptHTMLIconDiscovery(
                requestedURL: URL(string: "https://mail.google.com/")!,
                finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier")!
            )
            let rejectGmailRootRedirect = !FaviconCache.shouldAcceptHTMLIconDiscovery(
                requestedURL: URL(string: "https://gmail.com/")!,
                finalURL: URL(string: "https://accounts.google.com/ServiceLogin")!
            )
            let allowWWWRedirect = FaviconCache.shouldAcceptHTMLIconDiscovery(
                requestedURL: URL(string: "https://github.com/")!,
                finalURL: URL(string: "https://www.github.com/explore")!
            )
            let guardOK = rejectAuthRedirect && rejectGmailRootRedirect && allowWWWRedirect

            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-favicon-persist-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let gmailIconURL = URL(string: "https://ssl.gstatic.com/ui/v1/icons/mail/images/favicon_gmail_2026_v2.ico")!
            let cache1 = FaviconCache(cacheDirectory: tempDir.appendingPathComponent("favicons", isDirectory: true))
            cache1.registerLiveIconURL(gmailIconURL, forHost: "mail.google.com")
            cache1.flushPersistence()

            // Simulate app restart with a fresh FaviconCache pointing at the same directory
            let cache2 = FaviconCache(cacheDirectory: tempDir.appendingPathComponent("favicons", isDirectory: true))
            let diskOK = (cache2.liveIconURL(forHost: "mail.google.com") == gmailIconURL)

            // Simulate app restart with BrowserTab.faviconURLString persisted in state.json
            let stateURL = tempDir.appendingPathComponent("state.json")
            let store1 = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            let gmailTab = BrowserTab(
                title: "Inbox - Gmail",
                urlString: "https://mail.google.com/mail/u/0/#inbox",
                pinnedURLString: "https://gmail.com",
                faviconURLString: gmailIconURL.absoluteString,
                isFavorite: true
            )
            store1.spaces[store1.activeSpaceIndex].tabs.append(gmailTab)
            store1.saveImmediately()

            let store2 = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
            let restoredTab = store2.spaces.flatMap(\.tabs).first(where: { $0.id == gmailTab.id })
            let tabPersistOK = (restoredTab?.faviconURL == gmailIconURL) && (restoredTab?.pinnedURLString == "https://gmail.com")

            return (guardOK, diskOK, tabPersistOK)
        }.value
        check("FaviconCache rejects HTML icon discovery after cross-host auth redirects (e.g. mail.google.com -> accounts.google.com)", redirectGuardOK)
        check("FaviconCache persists live icon URLs to disk across app restarts", faviconDiskPersistOK)
        check("BrowserTab persists faviconURLString in state.json across app restarts", tabFaviconPersistOK)

        // 23. Pinned/Favorite Cmd+W reset, restart reset to fixed home URL, and empty-canvas + Cmd+T CommandBar launch state
        let pinnedLifecycleOK = await MainActor.run { () -> Bool in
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

            return freshLaunchOK && cmdWResetOK && restartOK
        }
        check("Pinned & Favorite tabs reset to home URL on Cmd+W and app restart, launching on empty canvas with Cmd+T CommandBar", pinnedLifecycleOK)

        // 24. New tabs open at the top of their own section instead of the bottom,
        // without disturbing the relative order of tabs that were already open
        let newTabTopOK = await MainActor.run { () -> Bool in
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

            return todayOrderOK && newTabActiveOK && favoriteOrderOK && pinnedOrderOK && folderOrderOK && todayUnchangedOK
        }
        check("New tabs open at the top of their section (Today, Favorites, Pinned, folder) preserving existing order", newTabTopOK)

        // 25. Display hold: selecting a tab whose WebView has not settled its first load yet
        // keeps the previously displayed tab on screen (no blank chrome-colored flash), and
        // the display switches once the new tab's first load settles.
        let displayHoldOK = await Task { @MainActor () -> Bool in
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-display-hold-\(UUID().uuidString)", isDirectory: true)
            let stateURL = tempDir.appendingPathComponent("state.json")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)

            // First tab: load local content and wait until the store marks it content-ready.
            let tabA = store.openTab(url: URL(string: "https://example.com")!)
            let managedA = store.ensureManagedTab(for: tabA, in: store.activeSpace)
            managedA.webView.loadHTMLString("<html><body>First</body></html>", baseURL: URL(string: "https://example.com"))
            let deadlineA = Date().addingTimeInterval(2.0)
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
            let deadlineB = Date().addingTimeInterval(2.0)
            while !store.contentReadyTabIDs.contains(tabB.id) && Date() < deadlineB {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let switchedAfterLoad = store.displayedManagedTab?.tabID == tabB.id

            return firstDisplayed && heldWhileLoading && switchedAfterLoad
        }.value
        check("Display hold keeps the previous tab on screen until a newly selected tab's WebView settles its first load", displayHoldOK)

        if CommandLine.arguments.contains("--live-youtube") {
            print("\nRunning live YouTube E2E layout & hollow-card audit...")
            let liveOK = await runLiveYouTubeAudit()
            check("Live YouTube search & rich-grid pages pass YouTubeLayoutAudit with zero hollow cards or ad leaks", liveOK)
        }

        print("Summary: \(passed) passed, \(failed) failed")
        if failed > 0 {
            Foundation.exit(1)
        }
    }

    /// Real WKWebView layout geometry test suite reproducing YouTube's 2026 Wiz (`.ytdRichItemRendererHighlightBorder` +
    /// `ad-slot-renderer.ytwAdSlotRendererHost`) & Polymer (`ytd-ad-slot-renderer`) 3-column grid.
    @MainActor
    private static func runYouTubeHollowCardRegressionSuite() async -> (Bool, Bool, Bool) {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-yt-layout-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let youtubeFixtureCSS = """
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body { background: #0f0f0f; color: #f1f1f1; font-family: -apple-system, sans-serif; width: 1200px; }
        ytd-rich-grid-renderer { display: block; width: 1200px; }
        #contents.ytd-rich-grid-renderer { display: flex; flex-wrap: wrap; width: 1200px; }
        ytd-rich-item-renderer, .ytdRichItemRendererHost {
            display: flex;
            align-items: flex-start;
            justify-content: center;
            position: relative;
            margin: 0 8px 32px 8px;
            width: calc(100% / 3 - 16px);
            min-height: 270px;
        }
        .ytdRichItemRendererHighlightBorder,
        ytd-rich-item-renderer.ytd-rich-item-renderer-highlight-border {
            border-radius: 8px;
            outline: 1px solid rgba(255, 255, 255, 0.16);
            outline-offset: 10px;
        }
        #content.ytd-rich-item-renderer { width: 100%; height: 100%; display: flex; flex-direction: column; }
        .ytwAdSlotRendererHost { display: block; width: 100%; height: 100%; }
        .thumb { display: block; width: 100%; height: 200px; background: #272727; border-radius: 12px; }
        .meta { padding-top: 10px; font-size: 14px; line-height: 20px; }
        ytd-rich-section-renderer { display: block; width: 100%; margin-bottom: 24px; }
        .promo-banner { width: 100%; height: 96px; background: #222; }
        .shorts-shelf { width: 100%; height: 180px; background: #181818; padding: 12px; }
        """

        let youtubeGridMarkup = """
        <script>
        window.ytInitialData = {
            adSlots: [{ adSlotRenderer: { id: "top-slot" } }],
            masthead: { adSlotRenderer: { id: "masthead-slot" } },
            contents: {
                twoColumnBrowseResultsRenderer: {
                    tabs: [{
                        tabRenderer: {
                            content: {
                                richGridRenderer: {
                                    contents: [
                                        { richItemRenderer: { content: { adSlotRenderer: { adId: "ad-col-1" } } } },
                                        { richItemRenderer: { content: { lockupViewModel: { contentId: "vid-1" } } } },
                                        { richSectionRenderer: { content: { statementBannerRenderer: { id: "banner-1" } } } },
                                        { richSectionRenderer: { content: { richShelfRenderer: { title: "ショート" } } } },
                                        { richItemRenderer: { content: { videoRenderer: { videoId: "vid-2" } } } }
                                    ]
                                }
                            }
                        }
                    }]
                }
            }
        };
        window.__parsedBrowseContinuation = JSON.parse(JSON.stringify({
            onResponseReceivedActions: [{
                appendContinuationItemsAction: {
                    continuationItems: [
                        { richItemRenderer: { content: { inFeedAdLayoutRenderer: { adId: "ad-cont" } } } },
                        { richItemRenderer: { content: { videoRenderer: { videoId: "vid-cont-1" } } } }
                    ]
                }
            }]
        }));
        </script>
        <ytd-rich-grid-renderer>
          <div id="contents" class="ytd-rich-grid-renderer">
            <!-- Case A (Screenshot 2): Column 1 Wiz ad card with .ytdRichItemRendererHighlightBorder + ad-slot-renderer.ytwAdSlotRendererHost -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytdRichItemRendererHighlightBorder">
              <div id="content" class="ytd-rich-item-renderer">
                <ad-slot-renderer class="ytwAdSlotRendererHost">
                  <div class="ytwAdGridCardImageFullMetadataButtonedViewModelHost">Sponsored Wiz Card</div>
                </ad-slot-renderer>
              </div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 1 -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid1" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid1">最強の朽ちていない武器7選</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 2 -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid2" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid2">爆炒藍色大肥魚</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case B (Screenshot 1): Column 3 Polymer ytd-ad-slot-renderer > ytd-in-feed-ad-layout-renderer inside bordered card -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytd-rich-item-renderer-highlight-border">
              <div id="content" class="ytd-rich-item-renderer">
                <ytd-ad-slot-renderer>
                  <ytd-in-feed-ad-layout-renderer>In-Feed Polymer Ad</ytd-in-feed-ad-layout-renderer>
                </ytd-ad-slot-renderer>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case C: Wiz Lockup Sponsored card with .ytwFeedAdMetadataViewModelHost & badge-shape.yt-badge-shape--ad -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <div class="ytwFeedAdMetadataViewModelHost">
                    <badge-shape class="yt-badge-shape yt-badge-shape--ad">スポンサー</badge-shape>
                    <a href="/watch?v=sponsored999">Promoted Lockup Video</a>
                  </div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case D: Hollow bordered ad shell whose inner ad failed/unhydrated -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytdRichItemRendererHighlightBorder">
              <div id="content" class="ytd-rich-item-renderer"></div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 3 (should shift up into Row 1 Column 3!) -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid3" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid3">3本目の通常動画</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case E: Rich section promo banner (must collapse completely) -->
            <ytd-rich-section-renderer id="promo-section">
              <div id="content">
                <ytd-statement-banner-renderer class="promo-banner">Statement Promo</ytd-statement-banner-renderer>
              </div>
            </ytd-rich-section-renderer>

            <!-- Organic Shorts shelf section (must NOT be hidden!) -->
            <ytd-rich-section-renderer id="shorts-section">
              <div id="content">
                <ytd-rich-shelf-renderer class="shorts-shelf">
                  <h2>ショート</h2>
                  <a href="/shorts/abc" style="display:inline-block;width:140px;height:120px;">Short 1</a>
                </ytd-rich-shelf-renderer>
              </div>
            </ytd-rich-section-renderer>
          </div>
        </ytd-rich-grid-renderer>
        """

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }

        // Part 1: Negative control — simulate the broken "inner-only hide" bug (only hiding inner ad tags while leaving outer ytd-rich-item-renderer visible)
        // and verify YouTubeLayoutAudit catches the hollow placeholder boxes!
        let brokenHTML = """
        <!doctype html><html><head><style>
        \(youtubeFixtureCSS)
        ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, .ytwAdGridCardImageFullMetadataButtonedViewModelHost { display: none !important; }
        </style></head><body>\(youtubeGridMarkup)</body></html>
        """
        let plainWV = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900))
        win.contentView = plainWV
        plainWV.loadHTMLString(brokenHTML, baseURL: URL(string: "https://www.youtube.com/")!)
        try? await Task.sleep(for: .milliseconds(450))

        var detectorCaughtHollow = false
        if let rawBroken = try? await plainWV.evaluateJavaScript(AdBlockEngine.youtubeLayoutAuditScriptSource()) as? String,
           let brokenReport = AdBlockEngine.decodeYouTubeLayoutAudit(rawBroken) {
            let hollowCount = brokenReport.anomalies.filter { $0.kind == "hollow-grid-card" }.count
            detectorCaughtHollow = !brokenReport.isClean && hollowCount >= 3
        }

        // Part 2: Positive verification — run full BrowserStore + ManagedWebTab + WKContentRuleList + youtubePageUserScriptSource
        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        await store.recompileAdBlocker(reloadActive: false)
        let tab = BrowserTab(title: "YT Layout Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        win.contentView = managed.webView

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        let fullHTML = "<!doctype html><html><head><style>\(youtubeFixtureCSS)</style></head><body>\(youtubeGridMarkup)</body></html>"
        managed.webView.loadHTMLString(fullHTML, baseURL: URL(string: "https://www.youtube.com/")!)
        let deadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(200))

        var layoutCleanOK = false
        if let rawClean = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
           let cleanReport = AdBlockEngine.decodeYouTubeLayoutAudit(rawClean) {
            let shortsPreserved = (try? await managed.evaluateJSInPageWorld(
                "String((document.getElementById('shorts-section')?.getBoundingClientRect().height || 0) > 50 && getComputedStyle(document.getElementById('promo-section')).display === 'none')"
            )) == "true"

            // All 4 ad grid cards must be hidden (display:none), all 3 organic videos must be visible & packed into Row 1 [Col1, Col2, Col3]
            layoutCleanOK = cleanReport.isClean
                && cleanReport.hasInjectedStyle
                && cleanReport.visibleGridCards == 3
                && cleanReport.hiddenGridCards == 4
                && cleanReport.firstRowXPositions.count == 3
                && cleanReport.firstRowXPositions[0] < 30
                && shortsPreserved
            if !layoutCleanOK {
                print("    [DEBUG] cleanReport = \(rawClean), shortsPreserved = \(shortsPreserved)")
            }
        }

        // Part 3: Verify Layer 1 JSON pruning stripped adSlotRenderer & statementBannerRenderer from ytInitialData & JSON.parse while keeping videos + Shorts shelf
        let jsonPruneProbe = try? await managed.evaluateJSInPageWorld(#"""
        JSON.stringify({
            hasAdSlots: 'adSlots' in window.ytInitialData,
            hasMasthead: 'masthead' in window.ytInitialData,
            gridKeys: window.ytInitialData.contents.twoColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.richGridRenderer.contents.map(
                c => Object.keys(c.richItemRenderer?.content || c.richSectionRenderer?.content || {})[0]
            ),
            contKeys: window.__parsedBrowseContinuation.onResponseReceivedActions[0].appendContinuationItemsAction.continuationItems.map(
                c => Object.keys(c.richItemRenderer?.content || {})[0]
            )
        })
        """#)
        let jsonPrunedOK = (jsonPruneProbe?.contains("\"hasAdSlots\":false") == true)
            && (jsonPruneProbe?.contains("\"hasMasthead\":false") == true)
            && (jsonPruneProbe?.contains("[\"lockupViewModel\",\"richShelfRenderer\",\"videoRenderer\"]") == true)
            && (jsonPruneProbe?.contains("[\"videoRenderer\"]") == true)
        if !jsonPrunedOK {
            print("    [DEBUG] jsonPruneProbe = \(jsonPruneProbe ?? "nil")")
        }

        return (detectorCaughtHollow, layoutCleanOK, jsonPrunedOK)
    }

    @MainActor
    private static func runRefactoredAdBlockStealthAndResilienceCheck() async -> Bool {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-adblock-refactor-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.adBlockSettings.disabledDomains = ["paused.example"]
        store.adBlockSettings.customFilters = """
        ||ads.tracker.test^$third-party
        ##div[broken-unclosed-selector
        ##.valid-custom-ad
        paused.example##.should-not-compile
        youtube.com##.custom-yt-promo:has(.promo-chip)
        youtube.com###player-ads
        """
        let rules = AdBlockEngine.buildRules(from: store.adBlockSettings)
        let suppressedDisabledDomain = (rules.domainCosmeticSelectors["paused.example"] == nil)
            && !rules.contentRuleListJSON.contains("should-not-compile")
        let strippedModifierDomain = rules.contentRuleListJSON.contains("ads\\\\.tracker\\\\.test")

        await store.recompileAdBlocker(reloadActive: false)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }

        // A) General page: broken selector must NOT break `.valid-custom-ad`, and zero `data-arch-*` attributes may leak into DOM
        let tab = BrowserTab(title: "Stealth Cosmetic Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        win.contentView = managed.webView

        var loaded1 = false
        managed.onDidFinishLoad = { _, _ in loaded1 = true }
        managed.webView.loadHTMLString(
            "<html><body><div id='ad1' class='valid-custom-ad' style='width:200px;height:80px'>Ad</div><p id='article'>Content</p></body></html>",
            baseURL: URL(string: "https://news.example/story")!
        )
        let d1 = Date().addingTimeInterval(2.5)
        while !loaded1 && Date() < d1 {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(150))

        let generalProbe = try? await managed.evaluateJSInPageWorld(
            "JSON.stringify({ adDisplay: getComputedStyle(document.getElementById('ad1')).display, articleDisplay: getComputedStyle(document.getElementById('article')).display, dataArchAttrs: Array.from(document.querySelectorAll('*')).some(el => Object.keys(el.dataset || {}).some(k => k.toLowerCase().includes('arch'))) })"
        )
        let generalOK = (generalProbe?.contains("\"adDisplay\":\"none\"") == true)
            && (generalProbe?.contains("\"articleDisplay\":\"block\"") == true)
            && (generalProbe?.contains("\"dataArchAttrs\":false") == true)
            && (managed.runtime.blockedCount >= 1)

        // B) YouTube page: custom `youtube.com##.custom-yt-promo:has(.promo-chip)` hides target, while `#player-ads` honeypot stays unhidden
        var loaded2 = false
        managed.onDidFinishLoad = { _, _ in loaded2 = true }
        managed.webView.loadHTMLString(
            "<html><body><div id='player-ads' style='width:10px;height:10px'></div><div id='ytpromo' class='custom-yt-promo'><span class='promo-chip'>Promo</span></div></body></html>",
            baseURL: URL(string: "https://www.youtube.com/")!
        )
        let d2 = Date().addingTimeInterval(2.5)
        while !loaded2 && Date() < d2 {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(150))

        let ytCustomProbe = try? await managed.evaluateJSInPageWorld(
            "JSON.stringify({ promoDisplay: getComputedStyle(document.getElementById('ytpromo')).display, honeypotDisplay: getComputedStyle(document.getElementById('player-ads')).display })"
        )
        let ytCustomOK = (ytCustomProbe?.contains("\"promoDisplay\":\"none\"") == true)
            && (ytCustomProbe?.contains("\"honeypotDisplay\":\"block\"") == true)

        if !(suppressedDisabledDomain && strippedModifierDomain && generalOK && ytCustomOK) {
            print("    [DEBUG] suppressed=\(suppressedDisabledDomain), stripped=\(strippedModifierDomain), generalProbe=\(generalProbe ?? "nil"), blocked=\(managed.runtime.blockedCount), ytCustomProbe=\(ytCustomProbe ?? "nil")")
        }
        return suppressedDisabledDomain && strippedModifierDomain && generalOK && ytCustomOK
    }

    @MainActor
    private static func runLiveYouTubeAudit() async -> Bool {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-live-yt-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        await store.recompileAdBlocker(reloadActive: false)

        let tab = store.openTab(url: URL(string: "https://www.youtube.com/results?search_query=%E8%BB%A2%E8%81%B7+SaaS+AI")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }
        win.contentView = managed.webView
        managed.webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 900)

        // 1. Live commercial search page audit
        let searchDeadline = Date().addingTimeInterval(12.0)
        while Date() < searchDeadline {
            try? await Task.sleep(for: .milliseconds(500))
            if let cStr = try? await managed.evaluateJSInPageWorld("String(document.querySelectorAll('ytd-video-renderer').length)"),
               let c = Int(cStr), c >= 2 {
                break
            }
        }
        guard let searchRaw = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
              let searchReport = AdBlockEngine.decodeYouTubeLayoutAudit(searchRaw) else {
            return false
        }
        print("    [LIVE YT SEARCH AUDIT] clean=\(searchReport.isClean), anomalies=\(searchReport.anomalies.count)")
        if !searchReport.isClean {
            print("    [LIVE YT SEARCH ANOMALIES] \(searchRaw)")
            return false
        }

        // 2. Live rich-grid page audit
        managed.webView.load(URLRequest(url: URL(string: "https://www.youtube.com/@YouTube/videos")!))
        let gridDeadline = Date().addingTimeInterval(12.0)
        while Date() < gridDeadline {
            try? await Task.sleep(for: .milliseconds(500))
            if let cStr = try? await managed.evaluateJSInPageWorld("String(document.querySelectorAll('ytd-rich-item-renderer').length)"),
               let c = Int(cStr), c >= 2 {
                break
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard let gridRaw = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
              let gridReport = AdBlockEngine.decodeYouTubeLayoutAudit(gridRaw) else {
            return false
        }
        print("    [LIVE YT GRID AUDIT] clean=\(gridReport.isClean), visibleCards=\(gridReport.visibleGridCards), firstRowX=\(gridReport.firstRowXPositions), anomalies=\(gridReport.anomalies.count)")
        if !gridReport.isClean {
            print("    [LIVE YT GRID ANOMALIES] \(gridRaw)")
        }
        return gridReport.isClean && gridReport.visibleGridCards >= 2
    }
}
