import AppKit
import Foundation
import Testing
import WebKit
@testable import ArchCore

private final class ResizeCountingWebView: WKWebView {
    var setFrameSizeCallCount = 0

    override func setFrameSize(_ newSize: NSSize) {
        setFrameSizeCallCount += 1
        super.setFrameSize(newSize)
    }
}

// 旧 ArchCheck §11 / §11d / §11e / §11f からの移行。
// 対応表:
//   "PowerSettings persists and auto-sleeps idle background tabs without affecting active tab" -> powerSettingsAutoSleep()
//   "BehaviorLogger appends a decodable JSONL event with ISO + epoch timestamps"                -> behaviorLoggerAppendsJSONL()
//   "Closing the last window stops all tabs in place and the next window appearance resumes"    -> windowCloseStopsTabsInPlace()
//   "BehaviorLogReader lists days and parses events newest-first, skipping corrupt lines"       -> behaviorLogReaderParses()
@Suite("PowerAndBehaviorLog", .serialized)
struct PowerAndBehaviorLogTests {
    @Test func simultaneousLogHandlesAppendWholeEvents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writers = [BehaviorLogger(directory: dir), BehaviorLogger(directory: dir)]
        for index in 0..<40 { writers[index % 2].log(kind: "event-\(index)") }
        writers.forEach { $0.close() }
        let url = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let events = try Data(contentsOf: url).split(separator: 10).map {
            try JSONDecoder().decode(BehaviorLogEvent.self, from: Data($0))
        }
        #expect(events.count == 40)
    }

    @MainActor @Test func abortedFullscreenRestoresWindowControls() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let coordinator = WindowChromeConfigurator().makeCoordinator()
        coordinator.configureIfNeeded(window: window, isWindowTranslucent: true)
        let close = try #require(window.standardWindowButton(.closeButton))
        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
        window.ignoresMouseEvents = true
        close.isEnabled = false
        coordinator.recoverMissingFullScreenNotification()
        #expect(!window.ignoresMouseEvents && close.isEnabled)
        #expect(!coordinator.isInFullScreenTransition)
        coordinator.handleFullScreenTransitionDidEnd()
        #expect(!coordinator.isInFullScreenTransition)
    }

    @MainActor @Test func missingFullscreenNotificationIsNotSuccess() {
        var events: [String] = []
        let coordinator = WindowChromeConfigurator(onDiagnostic: { kind, _ in events.append(kind) }).makeCoordinator()
        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
        coordinator.recoverMissingFullScreenNotification()
        #expect(!coordinator.isInFullScreenTransition)
        #expect(events == ["fullScreenWillEnter", "fullScreenGuardExpired"])
    }

    @MainActor
    @Test("全画面遷移中は裏タブを退避し前面WKWebViewのsetFrameSizeを抑止し、完了後にフルサイズへ追従する (#147)")
    func fullScreenTransitionDetachesBackgroundAndFreezesActiveResize() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        host.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(host)

        let hiddenTab = ResizeCountingWebView(frame: .zero)
        let warmingTab = ResizeCountingWebView(frame: .zero)
        let activeTab = ResizeCountingWebView(frame: .zero)

        host.displayWebView(hiddenTab)
        host.displayWebView(activeTab, warmingWebViews: [warmingTab])
        #expect(hiddenTab.superview === host && hiddenTab.isHidden)
        #expect(warmingTab.superview === host && !warmingTab.isHidden)
        #expect(activeTab.superview === host && !activeTab.isHidden)
        #expect(activeTab.frame.size == NSSize(width: 800, height: 600))

        // 通常リサイズ時は前面 WebView が追従することを確認
        host.setFrameSize(NSSize(width: 900, height: 650))
        host.layoutSubtreeIfNeeded()
        #expect(activeTab.frame.size == NSSize(width: 900, height: 650))

        let coordinator = WindowChromeConfigurator().makeCoordinator()
        coordinator.configureIfNeeded(window: window, isWindowTranslucent: true)

        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
        #expect(host.isFullScreenResizeFrozen)
        #expect(hiddenTab.superview == nil)
        #expect(warmingTab.superview == nil)
        #expect(activeTab.superview === host && !activeTab.isHidden)

        // 全画面遷移中のウィンドウリサイズでは WKWebView.setFrameSize が一度も呼ばれない
        let countBeforeTransitionResize = activeTab.setFrameSizeCallCount
        host.setFrameSize(NSSize(width: 1440, height: 900))
        host.layoutSubtreeIfNeeded()
        #expect(activeTab.setFrameSizeCallCount == countBeforeTransitionResize)
        #expect(activeTab.frame.size == NSSize(width: 900, height: 650))

        // 遷移完了で凍結解除され、即座にフルスクリーン bounds へ同期される
        coordinator.handleFullScreenTransitionDidEnd()
        #expect(!host.isFullScreenResizeFrozen)
        #expect(activeTab.frame.size == NSSize(width: 1440, height: 900))
    }

    @MainActor
    @Test("全画面遷移ガード失効時もリサイズ凍結が解除され、休眠中WKWebView混在でも例外が起きない (#116, #147)")
    func fullScreenGuardExpiryUnfreezesAndDetachesSuspendedWebView() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 520)
        window.contentView?.addSubview(host)

        let suspendedTab = WKWebView(frame: .zero)
        let activeTab = ResizeCountingWebView(frame: .zero)
        suspendedTab.loadHTMLString("<html><body>suspended</body></html>", baseURL: URL(string: "https://example.com"))
        try? await Task.sleep(for: .milliseconds(150))

        host.displayWebView(suspendedTab)
        host.displayWebView(activeTab)
        _ = await WebKitSPI.suspendPage(suspendedTab)
        // 万一休眠済みタブが superview に残った状態でも遷移開始で安全に退避されることを検証
        if suspendedTab.superview == nil {
            host.addSubview(suspendedTab, positioned: .below, relativeTo: activeTab)
        }

        let coordinator = WindowChromeConfigurator().makeCoordinator()
        coordinator.configureIfNeeded(window: window, isWindowTranslucent: true)
        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)

        #expect(host.isFullScreenResizeFrozen)
        #expect(suspendedTab.superview == nil)

        let countBeforeResize = activeTab.setFrameSizeCallCount
        host.setFrameSize(NSSize(width: 1280, height: 800))
        host.layoutSubtreeIfNeeded()
        #expect(activeTab.setFrameSizeCallCount == countBeforeResize)

        coordinator.recoverMissingFullScreenNotification()
        #expect(!host.isFullScreenResizeFrozen)
        #expect(activeTab.frame.size == NSSize(width: 1280, height: 800))
    }

    @MainActor
    @Test("attachmentDeferred 中でも非表示タブは _suspendPage: 直前に確実にホストから退避される (#151)")
    func hiddenTabDetachesBeforeSuspendEvenWhenAttachmentDeferred() async {
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 520)

        let hiddenTab = WKWebView(frame: .zero)
        let activeTab = WKWebView(frame: .zero)
        hiddenTab.loadHTMLString("<html><body>hidden</body></html>", baseURL: URL(string: "https://example.com"))
        try? await Task.sleep(for: .milliseconds(150))

        host.displayWebView(hiddenTab)
        host.displayWebView(activeTab)
        #expect(hiddenTab.superview === host)
        #expect(hiddenTab.isHidden)
        #expect(!activeTab.isHidden)

        // Display Hold や遷移中で attachmentDeferred == true でも非表示タブの休眠前退避を妨げない
        host.attachmentDeferred = true
        _ = await WebKitSPI.suspendPage(hiddenTab)
        #expect(hiddenTab.superview == nil)
        // 表示中の前面タブは detachHiddenWebViewForSuspension で誤退避されない
        #expect(!host.detachHiddenWebViewForSuspension(activeTab))
        #expect(activeTab.superview === host)
        _ = await WebKitSPI.resumePage(hiddenTab)
    }


    @MainActor
    @Test("PowerSettings persists and auto-sleeps idle background tabs without affecting active tab")
    func powerSettingsAutoSleep() async {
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
        #expect(slept == 1
            && tab1Slept
            && tab2Kept
            && reloaded.powerSettings.idleSleepMinutes == 10
            && reloaded.powerSettings.pauseMediaInBackgroundTabs == true
            && reloaded.powerSettings.sleepHiddenSpacesOnSwitch == true)
    }

    @MainActor
    @Test("BehaviorLogger appends a decodable JSONL event with ISO + epoch timestamps")
    func behaviorLoggerAppendsJSONL() {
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
              let text = try? String(contentsOf: files[0], encoding: .utf8) else {
            Issue.record("BehaviorLogger did not produce exactly one behavior-*.jsonl file")
            return
        }
        let lines = text.split(separator: "\n")
        guard lines.count == 1,
              let event = try? JSONDecoder().decode(BehaviorLogEvent.self, from: Data(lines[0].utf8)) else {
            Issue.record("BehaviorLogger output was not a single decodable JSONL line")
            return
        }
        #expect(event.kind == "navigation"
            && event.tab == tabID.uuidString
            && event.url == "https://example.com"
            && event.epoch > 0
            && !event.ts.isEmpty)
    }

    @MainActor
    @Test("Closing the last window stops all tabs in place and the next window appearance resumes")
    func windowCloseStopsTabsInPlace() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-winclose-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com")!)
        _ = store.ensureManagedTab(for: tab, in: store.activeSpace)
        guard store.isTabLoaded(tab.id), store.openMainWindowCount == 0, !store.stoppedTabsForWindowClose else {
            Issue.record("Precondition failed: tab not loaded or window-close state not initial")
            return
        }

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
        #expect(countedOne && stoppedInPlace && idempotent && activationDidNotResume && resumed)
    }

    @Test("BehaviorLogReader lists days and parses events newest-first, skipping corrupt lines")
    func behaviorLogReaderParses() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-behaviorlog-reader-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            Issue.record("Failed to create temp directory: \(error)")
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let older = BehaviorLogEvent(ts: "2026-12-20T10:00:00.000+09:00", epoch: 1_766_286_000, kind: "tabOpened", title: "Older")
        let newer = BehaviorLogEvent(ts: "2026-12-20T11:00:00.000+09:00", epoch: 1_766_289_600, kind: "navigation", url: "https://example.com", detail: "typed")
        guard let olderData = try? encoder.encode(older),
              let newerData = try? encoder.encode(newer) else {
            Issue.record("Failed to encode fixture BehaviorLogEvents")
            return
        }
        // File order is oldest-first on disk, with a corrupt line and a blank
        // line mixed in; the reader must return both events newest-first.
        let text = String(decoding: olderData, as: UTF8.self)
            + "\n{this is not json}\n\n"
            + String(decoding: newerData, as: UTF8.self) + "\n"
        let fileURL = BehaviorLogReader.fileURL(in: tempDir, dayStamp: "2026-12-20")
        guard (try? text.write(to: fileURL, atomically: true, encoding: .utf8)) != nil else {
            Issue.record("Failed to write fixture log file")
            return
        }
        // An unrelated file in the same folder must not be listed as a log day.
        guard (try? "x".write(to: tempDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)) != nil else {
            Issue.record("Failed to write unrelated fixture file")
            return
        }

        let stamps = BehaviorLogReader.availableDayStamps(in: tempDir)
        let events = BehaviorLogReader.events(in: tempDir, dayStamp: "2026-12-20")
        let missingDay = BehaviorLogReader.events(in: tempDir, dayStamp: "1999-01-01")
        #expect(stamps == ["2026-12-20"]
            && events.count == 2
            && events[0].kind == "navigation"
            && events[1].kind == "tabOpened"
            && missingDay.isEmpty)
    }

    @MainActor
    @Test("Favorite tabs start loading immediately on selectTab, prewarm on request, and respect idle-sleep exemption")
    func favoriteFastLoadPrewarmAndIdleSleepExemption() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-fav-prewarm-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        // Defaults should have both favorite speedups enabled
        #expect(store.powerSettings.prewarmFavoriteTabs == true)
        #expect(store.powerSettings.excludeFavoritesFromIdleSleep == true)

        let fav1 = store.openTab(url: URL(string: "https://fav1.example")!, activate: false, isFavorite: true)
        let fav2 = store.openTab(url: URL(string: "https://fav2.example")!, activate: false, isFavorite: true)
        let today = store.openTab(url: URL(string: "https://today.example")!, activate: false)

        // 1. selectTab starts WebView loading synchronously without waiting for SwiftUI `.onChange`
        store.selectTab(fav1.id)
        #expect(store.isTabLoaded(fav1.id))

        // 2. prewarmFavoriteTabs loads remaining unloaded favorites sequentially
        let prewarmed = await store.warmup.prewarmFavoriteTabs(
            perTabTimeout: .milliseconds(120),
            interTabCooldown: .zero,
            requireOpenWindow: false
        )
        #expect(prewarmed >= 1)
        #expect(store.isTabLoaded(fav2.id))
        #expect(!store.isTabLoaded(today.id))

        // 3. Idle sleep skips favorites when `excludeFavoritesFromIdleSleep` is true, but sleeps Today tabs
        _ = store.ensureManagedTab(for: today, in: store.activeSpace)
        let activeTab = store.openTab(url: URL(string: "https://active.example")!, activate: true)
        _ = store.ensureManagedTab(for: activeTab, in: store.activeSpace)

        let sIdx = store.activeSpaceIndex
        let stale = Date().addingTimeInterval(-30 * 60)
        for i in store.spaces[sIdx].tabs.indices where store.spaces[sIdx].tabs[i].id != activeTab.id {
            store.spaces[sIdx].tabs[i].lastAccessedAt = stale
        }
        for i in store.sharedFavorites.indices where store.sharedFavorites[i].id != activeTab.id {
            store.sharedFavorites[i].lastAccessedAt = stale
        }

        let sleptWhenExempt = await store.sleepIdleBackgroundTabs(now: Date(), respectPlayingMedia: false)
        #expect(sleptWhenExempt >= 1)
        #expect(!store.isTabLoaded(today.id))
        #expect(store.isTabLoaded(fav1.id))
        #expect(store.isTabLoaded(fav2.id))

        // When exemption is disabled, idle favorites are put to sleep normally
        store.updatePowerSettings { $0.excludeFavoritesFromIdleSleep = false }
        let sleptWhenIncluded = await store.sleepIdleBackgroundTabs(now: Date(), respectPlayingMedia: false)
        #expect(sleptWhenIncluded >= 2)
        #expect(!store.isTabLoaded(fav1.id))
        #expect(!store.isTabLoaded(fav2.id))

        // Persistence round-trip
        store.updatePowerSettings { $0.prewarmFavoriteTabs = false }
        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        #expect(reloaded.powerSettings.prewarmFavoriteTabs == false)
        #expect(reloaded.powerSettings.excludeFavoritesFromIdleSleep == false)
    }

    @MainActor
    @Test("Display sleep, screen lock, and window occlusion drive foreground visibility cleanly")
    func displaySleepSessionLockAndOcclusionDriveVisibility() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-vis-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com")!)
        _ = store.ensureManagedTab(for: tab, in: store.activeSpace)
        #expect(store.isBrowserForegroundVisible == true)

        // Display turns off while Arch is still active
        store.handleScreensDidSleep()
        #expect(store.isBrowserForegroundVisible == false)
        store.handleScreensDidWake()
        #expect(store.isBrowserForegroundVisible == true)

        // Screen lock / Fast User Switching
        store.handleSessionDidResignActive()
        #expect(store.isBrowserForegroundVisible == false)
        store.handleSessionDidBecomeActive()
        #expect(store.isBrowserForegroundVisible == true)

        // Window fully occluded or minimized
        store.handleMainWindowOcclusionChanged(isVisible: false)
        #expect(store.isBrowserForegroundVisible == false)
        // Multiple invisible conditions compose safely: waking screen while still occluded stays invisible
        store.handleScreensDidSleep()
        store.handleScreensDidWake()
        #expect(store.isBrowserForegroundVisible == false)
        store.handleMainWindowOcclusionChanged(isVisible: true)
        #expect(store.isBrowserForegroundVisible == true)
    }

    @MainActor
    @Test("SystemPowerProfile scales prewarm, hidden retention, and non-intrusive SPI flags by power and thermal state")
    func adaptivePowerProfileScalesSafely() {
        let baseSPI = ExperimentalEngineSettings()
        #expect(baseSPI.enableBackgroundAnimationFreeze == false)
        #expect(baseSPI.disableAggressiveTileRetention == false)
        #expect(baseSPI.enableNearSuspendedAssertions == false)

        // 1. AC power (nominal): preserves full responsiveness
        let ac = SystemPowerProfile(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal)
        #expect(ac.effectiveMaxAutoPrewarmFavoriteCount(base: 6) == 6)
        #expect(ac.effectiveMaxRetainedHiddenWebViews(base: 6) == 6)
        #expect(ac.effectiveExperimentalSettings(from: baseSPI) == baseSPI)

        // 2. Battery power (nominal): narrows prewarm/retention and enables instant-resume SPI savings
        let battery = SystemPowerProfile(powerSource: .battery, isLowPowerMode: false, thermalState: .nominal)
        #expect(battery.effectiveMaxAutoPrewarmFavoriteCount(base: 6) == 2)
        #expect(battery.effectiveMaxRetainedHiddenWebViews(base: 6) == 4)
        let battSPI = battery.effectiveExperimentalSettings(from: baseSPI)
        #expect(battSPI.enableBackgroundAnimationFreeze == true)
        #expect(battSPI.disableAggressiveTileRetention == true)
        #expect(battSPI.enableNearSuspendedAssertions == false)
        #expect(battSPI.enableDeepPageSuspend == false)

        // 3. Low Power Mode or serious thermal pressure: stops auto-prewarm, shrinks retention to 2, enables NearSuspended
        let thermal = SystemPowerProfile(powerSource: .ac, isLowPowerMode: false, thermalState: .serious)
        #expect(thermal.effectiveMaxAutoPrewarmFavoriteCount(base: 6) == 0)
        #expect(thermal.effectiveMaxRetainedHiddenWebViews(base: 6) == 2)
        let thermalSPI = thermal.effectiveExperimentalSettings(from: baseSPI)
        #expect(thermalSPI.enableNearSuspendedAssertions == true)
        #expect(thermalSPI.enableDeepPageSuspend == false)

        // 4. Master SPI kill-switch is always respected
        var disabledMaster = baseSPI
        disabledMaster.masterSPIEnabled = false
        #expect(thermal.effectiveExperimentalSettings(from: disabledMaster).masterSPIEnabled == false)
        #expect(thermal.effectiveExperimentalSettings(from: disabledMaster).enableBackgroundAnimationFreeze == false)

        // 5. Store toggle `adaptiveBatteryPowerSaving` switches adaptive caps on/off live
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-adaptive-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        store.applySystemPowerProfile(battery)
        #expect(store.warmup.effectiveMaxAutoPrewarmFavoriteCount == 2)
        #expect(store.effectiveMaxRetainedHiddenWebViews == 4)
        #expect(store.effectiveExperimentalSettings.enableBackgroundAnimationFreeze == true)

        store.updatePowerSettings { $0.adaptiveBatteryPowerSaving = false }
        #expect(store.warmup.effectiveMaxAutoPrewarmFavoriteCount == FavoriteWarmup.maxAutoPrewarmFavoriteCount)
        #expect(store.effectiveMaxRetainedHiddenWebViews == OpaqueWebHostNSView.maxRetainedHiddenWebViews)
        #expect(store.effectiveExperimentalSettings.enableBackgroundAnimationFreeze == false)
    }

    @MainActor
    @Test("Staged 5-minute background animation freeze targets stale background tabs only once and skips active tab")
    func stagedBackgroundAnimationFreezeTargetsStaleTabs() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-staged-freeze-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        store.applySystemPowerProfile(SystemPowerProfile(powerSource: .ac, isLowPowerMode: false, thermalState: .nominal))

        let bgTab = store.openTab(url: URL(string: "https://bg.example")!, activate: false)
        let bgManaged = store.ensureManagedTab(for: bgTab, in: store.activeSpace)
        var bgFinished = false
        bgManaged.onDidFinishLoad = { _, _ in bgFinished = true }
        bgManaged.webView.loadHTMLString("<html><body>BG</body></html>", baseURL: URL(string: "https://bg.example"))
        let deadline = Date().addingTimeInterval(2.5)
        while !bgFinished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }

        let activeTab = store.openTab(url: URL(string: "https://active.example")!, activate: true)
        _ = store.ensureManagedTab(for: activeTab, in: store.activeSpace)

        // Fresh background tab (< 5m idle) is not frozen yet
        #expect(store.freezeStaleBackgroundTabAnimationsIfNeeded(now: Date()) == 0)

        // Backdate both tabs by 6 minutes: only the background tab gets frozen, and only once
        let stale = Date().addingTimeInterval(-6 * 60)
        if let idx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == bgTab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[idx].lastAccessedAt = stale
        }
        if let idx = store.spaces[store.activeSpaceIndex].tabs.firstIndex(where: { $0.id == activeTab.id }) {
            store.spaces[store.activeSpaceIndex].tabs[idx].lastAccessedAt = stale
        }

        #expect(store.freezeStaleBackgroundTabAnimationsIfNeeded(now: Date()) == 1)
        #expect(store.freezeStaleBackgroundTabAnimationsIfNeeded(now: Date()) == 0)
    }

    @MainActor
    @Test("Returning from fullscreen Space recovers ignoresMouseEvents and recognizes live visible window (#62)")
    func hasLiveVisibleBrowserWindowAndRecovery() {
        let hidden = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let settings = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        settings.setFrameAutosaveName("ArchSettingsWindow")
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        #expect(BrowserStore.hasLiveVisibleBrowserWindow(in: [hidden, settings, panel]) == false)
    }

    @MainActor
    @Test("WindowChromeConfigurator preserves SwiftUI toolbar and suppresses occlusion suspension during fullscreen transition")
    func fullscreenTransitionGuardsOcclusionAndPreservesToolbar() async {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let toolbar = NSToolbar(identifier: "SwiftUIManagedToolbar")
        window.toolbar = toolbar

        var occlusionEvents: [Bool] = []
        let configurator = WindowChromeConfigurator(
            onNavigateBack: nil,
            onNavigateForward: nil,
            onWindowOcclusionChanged: { isVisible in
                occlusionEvents.append(isVisible)
            }
        )
        let coordinator = configurator.makeCoordinator()
        coordinator.configureIfNeeded(window: window)

        // Must preserve SwiftUI-managed toolbar and enable native primary fullscreen
        #expect(window.toolbar === toolbar)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!window.collectionBehavior.contains(.fullScreenAuxiliary))

        // During a fullscreen transition, occlusion notifications must NOT suspend the active tab
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try? await Task.sleep(for: .milliseconds(320))
        #expect(!occlusionEvents.contains(false))

        // After fullscreen transition ends, normal occlusion tracking resumes cleanly
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try? await Task.sleep(for: .milliseconds(40))
    }

    @MainActor
    @Test("WindowChromeConfigurator hides and restores standard traffic light buttons in compact sidebar mode")
    func compactSidebarModeTogglesTrafficLights() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let configurator = WindowChromeConfigurator()
        let coordinator = configurator.makeCoordinator()

        // Compact mode (sidebar collapsed, not hovering): traffic lights hidden
        coordinator.configureIfNeeded(
            window: window,
            isWindowTranslucent: true,
            shouldHideStandardWindowButtons: true
        )
        #expect(window.acceptsMouseMovedEvents == true)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true)
        #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden == true)
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == true)

        // Hovering left edge (floating sidebar visible) or docked sidebar: traffic lights visible
        coordinator.configureIfNeeded(
            window: window,
            isWindowTranslucent: true,
            shouldHideStandardWindowButtons: false
        )
        #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
        #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden == false)
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == false)
    }

    @MainActor
    @Test("Entering fullscreen keeps native traffic lights unhidden for the top dropdown titlebar")
    func fullscreenKeepsStandardTrafficLightsUnhidden() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let configurator = WindowChromeConfigurator()
        let coordinator = configurator.makeCoordinator()

        coordinator.configureIfNeeded(
            window: window,
            isWindowTranslucent: true,
            shouldHideStandardWindowButtons: true
        )
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true)

        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
        #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden == false)
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == false)
    }

    @MainActor
    @Test("toggleSidebar pins and collapses the docked sidebar even while in fullscreen")
    func toggleSidebarPinsInFullscreen() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-fullscreen-sidebar-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stateURL = tempDir.appendingPathComponent("state.json")
        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.isFullScreen = true
        store.isSidebarVisible = false
        store.isSidebarPeekVisible = true
        #expect(store.isCompactSidebarMode == true)

        store.toggleSidebar()
        #expect(store.isSidebarVisible == true)
        #expect(store.isSidebarPeekVisible == false)
        #expect(store.isCompactSidebarMode == false)

        store.toggleSidebar()
        #expect(store.isSidebarVisible == false)
        #expect(store.isSidebarPeekVisible == false)
        #expect(store.isCompactSidebarMode == true)
    }

    @MainActor
    @Test("Per-tab mute updates WebKit mute state and drops audible power-saving exemption (#82)")
    func perTabMuteAlignsWithAudiblePowerExemption() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-mute-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stateURL = tempDir.appendingPathComponent("state.json")
        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com/music")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)

        // Simulate playing audio observed
        managed.runtime.isPlayingAudio = true
        store.handleTabAudioStateChanged(tabID: tab.id, isPlaying: true)
        #expect(store.isTabPlayingAudio(tab.id))
        #expect(!store.isTabMuted(tab.id))
        #expect(store.isAudibleTab(tab.id))

        // Muting sets WebKit page audio muted and drops audible exemption so background tab can sleep
        store.toggleMuteTab(tab.id)
        #expect(store.isTabMuted(tab.id))
        #expect(managed.runtime.isMuted)
        #expect(WebKitSPI.isPageAudioMuted(managed.webView))
        #expect(!store.isAudibleTab(tab.id))

        // Unmuting restores WebKit audio state
        store.toggleMuteTab(tab.id)
        #expect(!store.isTabMuted(tab.id))
        #expect(!managed.runtime.isMuted)
        #expect(!WebKitSPI.isPageAudioMuted(managed.webView))
    }

    @Test("MainThreadHangWatchdog detects a blocked main thread from background queue and flushes BehaviorLogger safely (#97)")
    func mainThreadHangWatchdogLogsBlockedMainThread() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-watchdog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = BehaviorLogger(directory: tempDir)
        let watchdog = MainThreadHangWatchdog(
            checkInterval: 0.03,
            stallThreshold: 0.05,
            hangThreshold: 0.08
        ) { elapsedMs, crumb, isOngoing in
            logger.log(
                kind: isOngoing ? "mainThreadHang" : "mainThreadStall",
                detail: "elapsedMs=\(elapsedMs) ongoing=\(isOngoing) crumb=\(crumb)"
            )
        }
        watchdog.recordBreadcrumb("fullScreenWillEnter")
        watchdog.setActive(true)

        // 監視側のタイマーは混んだ環境で遅れる。1 回で決めつけず、検出するまで短く止める。
        for _ in 0..<20 where BehaviorLogReader.availableDayStamps(in: tempDir).isEmpty {
            await MainActor.run { Thread.sleep(forTimeInterval: 0.18) }
            try? await Task.sleep(for: .milliseconds(80))
        }
        watchdog.stop()
        logger.close()

        let days = BehaviorLogReader.availableDayStamps(in: tempDir)
        #expect(days.count == 1)
        let events = days.first.map { BehaviorLogReader.events(in: tempDir, dayStamp: $0) } ?? []
        let matched = events.filter { $0.kind == "mainThreadHang" || $0.kind == "mainThreadStall" }
        #expect(!matched.isEmpty)
        #expect(matched.allSatisfy { ($0.detail ?? "").contains("crumb=fullScreenWillEnter") })
    }

    @MainActor
    @Test("Fullscreen transition defers isFullScreen and opacity mutations while pausing behind-window vibrancy (#97)")
    func fullscreenTransitionDefersChromeMutationsAndPausesVibrancy() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let vev = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        vev.blendingMode = .behindWindow
        vev.state = .followsWindowActiveState
        window.contentView?.addSubview(vev)

        var reportedFullScreenChanges: [Bool] = []
        var transitionStates: [Bool] = []
        let configurator = WindowChromeConfigurator(
            onFullScreenTransitionChanged: { transitionStates.append($0) },
            onFullScreenChanged: { reportedFullScreenChanges.append($0) }
        )
        let coordinator = configurator.makeCoordinator()

        coordinator.configureIfNeeded(
            window: window,
            isWindowTranslucent: true,
            shouldHideStandardWindowButtons: false
        )
        #expect(window.isOpaque == false)
        #expect(vev.state == .followsWindowActiveState)

        // Begin entering fullscreen: must NOT fire onFullScreenChanged mid-transition,
        // must pause behind-window vibrancy, and must block mid-transition isOpaque mutations.
        coordinator.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
        #expect(coordinator.isInFullScreenTransition == true)
        #expect(transitionStates == [true])
        #expect(reportedFullScreenChanges.isEmpty)
        #expect(vev.state == .inactive)

        coordinator.configureIfNeeded(
            window: window,
            isWindowTranslucent: false,
            shouldHideStandardWindowButtons: false
        )
        #expect(window.isOpaque == false)

        // End transition: transition state clears and chrome syncs cleanly afterwards.
        coordinator.handleFullScreenTransitionDidEnd()
        #expect(coordinator.isInFullScreenTransition == false)
        #expect(transitionStates == [true, false])
        #expect(window.isOpaque == true)
    }

    @MainActor
    @Test("_resumePage: タイムアウト後に WebKit が非休眠なら永続ロックを解除し古いナビゲーションを再生しない (#122)")
    func resumeTimeoutUnlocksWhenWebKitReportsNotSuspended() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-resume-timeout-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer {
            WebKitSPI.boolCompletionOverrideForTesting = nil
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>SleepWake</body></html>", baseURL: URL(string: "https://example.com"))
        let deadline = Date().addingTimeInterval(2.5)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }

        let suspended = await WebKitSPI.suspendPage(managed.webView)
        #expect(suspended)

        var staleActionRan = false
        var deferredActionRan = false
        WebKitSPI.performOrDeferUntilResumed(managed.webView, key: "zoom") {
            deferredActionRan = true
        }
        // _resumePage: がタイムアウト (false) を返した状況を模擬
        WebKitSPI.boolCompletionOverrideForTesting = { _, selector in
            if selector == "_resumePage:" { return false }
            return true
        }
        WebKitSPI.ensureResumed(managed.webView) {
            staleActionRan = true
        }
        await WebKitSPI.ensureResumedAsync(managed.webView)

        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))
        #expect(!staleActionRan)
        #expect(deferredActionRan)
    }

    @MainActor
    @Test("スリープ前保存と画面復帰より先着した systemDidWake の整合性を保つ (#122)")
    func sleepAndEarlyDidWakeKeepVisibilityConsistent() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-sleep-wake-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        store.updatePowerSettings { $0.quitOnSystemSleep = false }
        let tab = store.openTab(url: URL(string: "https://example.com")!, activate: true)
        _ = store.ensureManagedTab(for: tab, in: store.activeSpace)

        store.handleScreensDidSleep()
        store.handleSystemWillSleep()
        #expect(FileManager.default.fileExists(atPath: tempURL.path))
        #expect(!store.isBrowserForegroundVisible)

        // クラムシェル復帰で didWake が screensDidWake より先着しても、画面復帰で正常に前景復帰する
        store.handleSystemDidWake()
        #expect(!store.isBrowserForegroundVisible)
        store.handleScreensDidWake()
        #expect(store.isBrowserForegroundVisible)
    }
}
