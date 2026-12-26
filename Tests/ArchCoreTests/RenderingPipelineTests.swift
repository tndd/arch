import AppKit
import Foundation
import Testing
import WebKit
import ArchCore

// 旧 ArchCheck §12 "Phase A rendering pipeline" と §13 "Phase B" からの移行。
// 対応表:
//   "Phase A rendering pipeline: opaque WebView + CALayer continuous corners + Equatable container + cached folder icon" -> phaseARenderingPipeline()
//   "Phase B WebKitSPI runtime probe detects all core macOS 15 SPIs & _WKFeatures"          -> phaseBSPIRuntimeProbe()
//   "Phase B Crash-Loop Safe Mode watchdog engages after 2 incomplete boots and resets cleanly" -> phaseBSafeModeWatchdog()
//   "Phase B ExperimentalEngineSettings applies to WKWebView and persists cleanly"          -> phaseBExperimentalSettings()
@Suite("RenderingPipeline", .serialized)
struct RenderingPipelineTests {

    @MainActor
    @Test("Phase A rendering pipeline: opaque WebView + CALayer continuous corners + Equatable container + cached folder icon")
    func phaseARenderingPipeline() {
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

        #expect(hostOpaque && webViewOpaque && equatableOK && cacheOK)
    }

    @MainActor
    @Test("Phase B WebKitSPI runtime probe detects all core macOS 15 SPIs & _WKFeatures")
    func phaseBSPIRuntimeProbe() {
        let probe = WebKitSPI.probeAllCapabilities()
        let availableSymbols = Set(probe.filter(\.isAvailable).map(\.symbol))
        #expect(availableSymbols.contains("_setHiddenPageDOMTimerThrottlingAutoIncreases:")
            && availableSymbols.contains("_suspendPage:")
            && availableSymbols.contains("_resumePage:")
            && availableSymbols.contains("_pauseAllAnimationsWithCompletionHandler:")
            && availableSymbols.contains("ShouldTakeNearSuspendedAssertions")
            && availableSymbols.contains("ForceWebGLUsesLowPower")
            && availableSymbols.contains("_setResourceUsageOverlayVisible:")
            && availableSymbols.contains("_setCompositingBordersVisible:"))
    }

    @MainActor
    @Test("Phase B Crash-Loop Safe Mode watchdog engages after 2 incomplete boots and resets cleanly")
    func phaseBSafeModeWatchdog() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-phase-b-\(UUID().uuidString)", isDirectory: true)
        let sentinelURL = tempDir.appendingPathComponent("spi_boot_sentinel.json")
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

        #expect(boot1Normal && boot2Normal && boot3SafeMode && clearedOK)
    }

    @MainActor
    @Test("Phase B ExperimentalEngineSettings applies to WKWebView and persists cleanly")
    func phaseBExperimentalSettings() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-phase-b-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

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
        // During unsettled initial load, inactiveSchedulingPolicy stays .none (#99) until settled.
        let unthrottledDuringBoot = managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none
        managed.hydrationGraceDelay = .zero
        managed.webView.loadHTMLString("<html><body>OK</body></html>", baseURL: URL(string: "https://example.com"))
        let deadline = Date().addingTimeInterval(5.0)
        while !managed.hasSettledInitialLoad && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let prefApplied = managed.webView.configuration.preferences.inactiveSchedulingPolicy == .throttle

        store.saveImmediately()
        let reloaded = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let persistedOK = reloaded.experimentalSettings.inactiveSchedulingPolicy == .throttle
            && reloaded.experimentalSettings.enableDeepPageSuspend == true
            && reloaded.experimentalSettings.prefer60FPS == false
            && reloaded.experimentalSettings.showResourceUsageOverlay == true

        #expect(unthrottledDuringBoot)
        #expect(prefApplied)
        #expect(persistedOK)
        #expect(diag.webProcessPID >= 0)
    }

    @MainActor
    @Test("OpaqueWebHostNSView retains recent hidden WebViews for instant tab switches and enforces cap")
    func opaqueHostRetainsHiddenWebViewsWithCap() {
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        let views = (0..<9).map { _ in WKWebView(frame: .zero) }

        host.displayWebView(views[0])
        host.displayWebView(views[1])
        #expect(host.subviews.contains(views[0]) && views[0].isHidden == true)
        #expect(host.subviews.contains(views[1]) && views[1].isHidden == false)

        // Switching back to views[0] reveals it without re-attaching
        host.displayWebView(views[0])
        #expect(views[0].isHidden == false && views[1].isHidden == true)

        // Displaying more than maxRetainedHiddenWebViews + 1 evicts oldest hidden views
        for v in views {
            host.displayWebView(v)
        }
        #expect(host.subviews.count == OpaqueWebHostNSView.maxRetainedHiddenWebViews + 1)
        #expect(views.last?.isHidden == false)
    }

    @MainActor
    @Test("OpaqueWebHostNSView attaches warming WebViews below target (or alone when target is nil) so initial loads run in-window")
    func opaqueHostAttachesWarmingWebViewsInWindow() {
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        let target = WKWebView(frame: .zero)
        let warming = WKWebView(frame: .zero)

        // Launch state: target is nil, warming attaches at full bounds with isHidden == false
        host.displayWebView(nil, warmingWebViews: [warming])
        #expect(host.subviews.contains(warming))
        #expect(warming.isHidden == false)

        // Held previous tab on top, warming tab stays visible behind it
        host.displayWebView(target, warmingWebViews: [warming])
        #expect(host.subviews.contains(target))
        #expect(host.subviews.contains(warming))
        #expect(target.isHidden == false)
        #expect(warming.isHidden == false)
        #expect(host.subviews.last === target)

        // Once warming becomes target, it moves to front and old target hides
        host.displayWebView(warming, warmingWebViews: [])
        #expect(host.subviews.last === warming)
        #expect(warming.isHidden == false)
        #expect(target.isHidden == true)
    }

    @MainActor
    @Test("Initial load protects .suspend scheduling policy until first navigation settles")
    func initialLoadRelaxesSuspendPolicyUntilSettled() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-suspend-policy-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.updateExperimentalSettings {
            $0.masterSPIEnabled = true
            $0.inactiveSchedulingPolicy = .suspend
            $0.enableDeepPageSuspend = true
        }

        let tab = store.openTab(url: URL(string: "https://example.com")!)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.hydrationGraceDelay = .milliseconds(120)
        let relaxedWhileLoading = !managed.hasSettledInitialLoad
            && managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none

        // Backgrounding while initial load is still unsettled must NOT trigger _suspendPage:
        managed.setBackgroundPowerState(true, settings: store.experimentalSettings)
        let notSuspendedDuringBoot = !WebKitSPI.isSuspendedOrSuspending(managed.webView)

        // Once first navigation settles, stay .none through the SPA hydration grace (#70, #99),
        // then promote to the user's configured .suspend policy afterwards.
        managed.webView.loadHTMLString("<html><body>Ready</body></html>", baseURL: URL(string: "https://example.com"))
        let deadline = Date().addingTimeInterval(5.0)
        while !managed.hasSettledInitialLoad && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let unthrottledDuringHydration = managed.hasSettledInitialLoad
            && !managed.hasCompletedHydrationGrace
            && managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none

        // Backgrounding during hydration grace must also hold off _suspendPage: (#99).
        managed.setBackgroundPowerState(true, settings: store.experimentalSettings, deepSuspendGrace: .zero)
        let notSuspendedDuringHydration = !WebKitSPI.isSuspendedOrSuspending(managed.webView)

        let promoteDeadline = Date().addingTimeInterval(3.0)
        while !managed.hasCompletedHydrationGrace && Date() < promoteDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let restoredAfterGrace = managed.hasCompletedHydrationGrace
            && managed.webView.configuration.preferences.inactiveSchedulingPolicy == .suspend

        #expect(relaxedWhileLoading)
        #expect(notSuspendedDuringBoot)
        #expect(unthrottledDuringHydration)
        #expect(notSuspendedDuringHydration)
        #expect(restoredAfterGrace)
    }

    @MainActor
    @Test("TabUserScriptTemplateCache reuses templates across tabs and substitutes per-tab event channels")
    func scriptTemplateCacheReusesTemplates() {
        let cache = TabUserScriptTemplateCache()
        let adSettings = AdBlockSettings(
            isEnabled: true,
            blockAds: true,
            blockTrackers: false,
            blockAnnoyances: false,
            customFilters: "##.promo\nexample.com##.ad-slot"
        )
        let compiled = AdBlockEngine.buildRules(from: AdBlockSettings(
            isEnabled: true,
            blockAds: false,
            blockTrackers: false,
            blockAnnoyances: false,
            customFilters: "##.promo\nexample.com##.ad-slot"
        ))
        let first = cache.adBlockScripts(settings: adSettings, compiled: compiled, eventChannel: "__yt_ab_tabA")
        let second = cache.adBlockScripts(settings: adSettings, compiled: compiled, eventChannel: "__yt_ab_tabB")
        #expect(first.generalCosmetic.contains("__yt_ab_tabA") && !first.generalCosmetic.contains("__yt_ab_tabB"))
        #expect(second.generalCosmetic.contains("__yt_ab_tabB") && !second.generalCosmetic.contains("__yt_ab_tabA"))
        #expect(first.youtubeHooks.contains("__yt_ab_tabA") && second.youtubeHooks.contains("__yt_ab_tabB"))

        let dark1 = cache.darkModeScript(settings: DarkModeSettings(global: DarkModeSiteConfig(activation: .on)))
        let dark2 = cache.darkModeScript(settings: DarkModeSettings(global: DarkModeSiteConfig(activation: .off)))
        #expect(dark1 != dark2)
    }

    @MainActor
    @Test("WebKitSPI single-property getters match full tab diagnostics")
    func spiSinglePropertyGettersMatchDiagnostics() {
        let webView = WKWebView(frame: .zero)
        let diag = WebKitSPI.inspectTab(webView)
        #expect(WebKitSPI.isPlayingAudio(webView) == diag.isPlayingAudio)
        #expect(WebKitSPI.hasSleepDisabler(webView) == diag.hasSleepDisabler)
        // Call twice to exercise verified IMP cache hit path
        #expect(WebKitSPI.isPlayingAudio(webView) == diag.isPlayingAudio)
        #expect(WebKitSPI.hasSleepDisabler(webView) == diag.hasSleepDisabler)
    }
}
