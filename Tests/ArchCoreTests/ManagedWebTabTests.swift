import AppKit
import Foundation
import Testing
import WebKit
@testable import ArchCore

// 旧 ArchCheck §11g / §18 / §19(後半) / §20 からの移行。
// 対応表:
//   "ManagedWebTab answers runOpenPanel so file inputs open a Finder panel"                 -> answersRunOpenPanel()
//   "ManagedWebTab hides window.webkit & __arch* globals from .page world with native Safari UA" -> hidesGlobalsFromPageWorld()
//   "ManagedWebTab.reload() safely resumes a suspended WKWebView instead of crashing"           -> reloadResumesSuspendedWebView()
//   "ManagedWebTab detects login/password inputs dynamically for contextual URL bar Key icon"   -> detectsLoginInputs()
//   "ObjC exception firewall traps NSInternalInconsistencyException without unwinding Swift frames" -> objcExceptionFirewall()
//   "Deep Page Suspend (_suspendPage:) handles DarkMode, Media, Zoom, JS, and rapid tab switches with zero exceptions" -> deepPageSuspendTorture()
//   "loadedActiveManagedTab avoids View.body state mutations and tab switches dismiss transient popovers"              -> pureLoadedActiveManagedTab()
@Suite("ManagedWebTab", .serialized)
struct ManagedWebTabTests {

    @MainActor
    @Test("ManagedWebTab hides window.webkit & __arch* globals from .page world with native Safari UA")
    func hidesGlobalsFromPageWorld() async {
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
        #expect(stealth)
    }

    @MainActor
    @Test("ManagedWebTab.reload() safely resumes a suspended WKWebView instead of crashing")
    func reloadResumesSuspendedWebView() async {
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

        // Suspend page and ensure ManagedWebTab.reload() resumes cleanly instead of throwing NSInternalInconsistencyException
        let didSuspend = await WebKitSPI.suspendPage(managed.webView)
        managed.reload()
        let resumeDeadline = Date().addingTimeInterval(2.5)
        var resumed = !WebKitSPI.isPageSuspended(managed.webView)
        while !resumed && Date() < resumeDeadline {
            try? await Task.sleep(for: .milliseconds(30))
            resumed = !WebKitSPI.isPageSuspended(managed.webView)
        }
        #expect(didSuspend && resumed)
    }

    @MainActor
    @Test("ManagedWebTab detects login/password inputs dynamically for contextual URL bar Key icon")
    func detectsLoginInputs() async {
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

        #expect(detectedLogin && clearedOnArticle)
    }

    @MainActor
    @Test("ObjC exception firewall traps NSInternalInconsistencyException without unwinding Swift frames")
    func objcExceptionFirewall() {
        let caughtExceptionCleanly = !WebKitSPI.performSafely("testException") {
            NSException(name: .internalInconsistencyException, reason: "Simulated WKWebView suspended exception", userInfo: nil).raise()
        }
        #expect(caughtExceptionCleanly)
    }

    @MainActor
    @Test("Deep Page Suspend (_suspendPage:) handles DarkMode, Media, Zoom, JS, and rapid tab switches with zero exceptions")
    func deepPageSuspendTorture() async {
        let (_, tortureOK) = await Self.runSection20Scenario()
        #expect(tortureOK)
    }

    @MainActor
    @Test("loadedActiveManagedTab avoids View.body state mutations and tab switches dismiss transient popovers")
    func pureLoadedActiveManagedTab() async {
        let (pureOK, _) = await Self.runSection20Scenario()
        #expect(pureOK)
    }

    // 旧 §20 のシナリオ本体（torture 検査と pure-body 検査は同一シナリオの2側面のため、
    // 移行後も元の操作列をそのまま1つのヘルパーで実行し、両結果を返す）。
    @MainActor
    private static func runSection20Scenario() async -> (pureBodyAndPopoverDismiss: Bool, deepSuspendTorture: Bool) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-deep-suspend-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.deepSuspendGraceDelay = .zero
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
            return (false, false)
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
            pureBeforeLoad && loadedAfterHook && popoversDismissed,
            tabASuspended && stayedSuspendedInBackground && resumedCleanly && deferredZoomApplied && darkStylePresent
        )
    }

    // Clicking an <input type=file> must reach ManagedWebTab's WKUIDelegate
    // open-panel handler; without it, file inputs never reach a Finder panel.
    // The presenter seam answers in place of a real NSOpenPanel so the whole
    // loop (click -> delegate -> chosen file back into the page) is exercised
    // without UI.
    @MainActor
    @Test("ManagedWebTab answers runOpenPanel so file inputs open a Finder panel")
    func answersRunOpenPanel() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-openpanel-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let chosenFile = tempDir.appendingPathComponent("picked.txt")
        FileManager.default.createFile(atPath: chosenFile.path, contents: Data("x".utf8))

        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        let tab = store.openTab(url: URL(string: "https://example.com")!)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)

        var receivedParameters: WKOpenPanelParameters?
        managed.openPanelPresenter = { parameters, completion in
            receivedParameters = parameters
            completion([chosenFile])
        }

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        managed.webView.loadHTMLString(
            "<html><body><input type='file' id='arch-upload' multiple></body></html>",
            baseURL: URL(string: "https://example.com/upload")
        )
        let loadDeadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(didFinish)

        _ = try? await managed.evaluateJSInPageWorld("document.getElementById('arch-upload').click()")
        let panelDeadline = Date().addingTimeInterval(2.5)
        while receivedParameters == nil && Date() < panelDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let receivedParameters else {
            Issue.record("runOpenPanel was not called for the file input click")
            return
        }
        // The page asked for a multi-select file chooser (input has `multiple`,
        // no directory selection), and the delegate must see exactly that.
        #expect(receivedParameters.allowsMultipleSelection)
        #expect(!receivedParameters.allowsDirectories)

        // The chosen file must land back in the page's input.
        var filesInPage: String?
        let filesDeadline = Date().addingTimeInterval(2.5)
        while Date() < filesDeadline {
            filesInPage = try? await managed.evaluateJSInPageWorld(
                "(() => { const f = document.getElementById('arch-upload').files; return f.length + ':' + (f.length ? f[0].name : ''); })()"
            )
            if filesInPage == "1:picked.txt" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(filesInPage == "1:picked.txt")
    }

    @MainActor
    @Test("ManagedWebTab findInPage finds case-insensitive matches, steps forward/backward, and clears")
    func findInPageMatchesAndClears() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-find-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Find Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        store.spaces[store.activeSpaceIndex].activeTabID = tab.id
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 640, height: 480)

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        managed.webView.loadHTMLString(
            "<html><body><p>Al<b>pha</b> beta ALPHA gamma alpha</p><div hidden><span>alpha</span></div><script>const alpha = 'ignored';</script></body></html>",
            baseURL: URL(string: "https://example.com/find")
        )
        let deadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        let first = await managed.findInPage(query: "alpha", backwards: false)
        #expect(first.matchFound == true && first.totalMatches == 3 && first.currentIndex == 1)

        let next = await managed.findInPage(query: "alpha", backwards: false)
        #expect(next.matchFound == true && next.totalMatches == 3 && next.currentIndex == 2)

        let prev = await managed.findInPage(query: "alpha", backwards: true)
        #expect(prev.matchFound == true && prev.totalMatches == 3 && prev.currentIndex == 1)

        let missing = await managed.findInPage(query: "zzzz_not_present", backwards: false)
        #expect(missing.matchFound == false && missing.totalMatches == 0 && missing.currentIndex == 0)

        managed.clearFindInPage()

        store.presentFindBar()
        #expect(store.isFindBarPresented == true)
        store.dismissFindBar()
        #expect(store.isFindBarPresented == false && store.findTotalMatches == 0)
    }

    @MainActor
    @Test("ManagedWebTab resumes muted autoplay video after attaching to window (#35)")
    func resumesMutedAutoplayVideoAfterWindowAttach() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-autoplay-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Autoplay Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        let html = """
        <!doctype html><html><body>
        <video id="avatar" autoplay loop muted playsinline width="64" height="64"></video>
        <script>
        const c = document.createElement('canvas');
        c.width = 32; c.height = 32;
        c.getContext('2d').fillRect(0, 0, 32, 32);
        const v = document.getElementById('avatar');
        v.srcObject = c.captureStream(5);
        v.play().catch(() => {});
        </script>
        </body></html>
        """
        // Load while detached from any NSWindow (display-hold condition)
        managed.webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/profile"))
        let loadDeadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        // Attach into a host window — ArchWebView.viewDidMoveToWindow triggers resumeMutedAutoplayVideosIfNeeded()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = managed.webView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var pausedState: String?
        let resumeDeadline = Date().addingTimeInterval(2.5)
        while Date() < resumeDeadline {
            pausedState = try? await managed.evaluateJSInPageWorld("String(document.getElementById('avatar').paused)")
            if pausedState == "false" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(pausedState == "false")
    }

    @MainActor
    @Test("ManagedWebTab hides WebKit play overlay on React-style muted video and resumes after media suspend cycle (#35)")
    func hidesOverlayAndResumesReactMutedVideoAfterSuspendCycle() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-react-video-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "React Video Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = managed.webView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        // React renders `<video autoPlay loop muted playsInline>` WITHOUT the `muted` HTML attribute,
        // setting `v.muted = true` strictly as a DOM property.
        let html = """
        <!doctype html><html><body>
        <video id="react-avatar" loop playsinline width="64" height="64"></video>
        <script>
        const c = document.createElement('canvas');
        c.width = 32; c.height = 32;
        c.getContext('2d').fillRect(0, 0, 32, 32);
        const v = document.getElementById('react-avatar');
        v.muted = true;
        v.srcObject = c.captureStream(5);
        v.play().catch(() => {});
        </script>
        </body></html>
        """
        managed.webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/chat"))
        let loadDeadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        // Verify document-start stylesheet covers `video:not([controls])` (no `[muted]` attribute required)
        let styleText = try? await managed.evaluateJSInPageWorld(
            "document.getElementById('arch-non-controlled-video-overlay-fix')?.textContent ?? ''"
        )
        #expect(styleText?.contains("video:not([controls])::-webkit-media-controls-start-playback-button") == true)
        #expect(styleText?.contains("video:not([controls])::-webkit-media-controls-overlay-play-button") == true)

        // Simulate app resign-active / tab-switch media suspension, then return to foreground
        managed.setMediaPlaybackSuspended(true)
        try? await Task.sleep(for: .milliseconds(150))
        managed.setMediaPlaybackSuspended(false)

        var pausedState: String?
        let resumeDeadline = Date().addingTimeInterval(2.5)
        while Date() < resumeDeadline {
            pausedState = try? await managed.evaluateJSInPageWorld(
                "String(document.getElementById('react-avatar').paused)"
            )
            if pausedState == "false" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(pausedState == "false")
    }

    @MainActor
    @Test("ManagedWebTab suppresses WebKit forced autoplay controls under low power mode and replays on gesture (#35)")
    func suppressesForcedAutoplayControlsUnderLowPowerMode() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-lowpower-video-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Low Power Video Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = managed.webView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        let html = """
        <!doctype html><html><body></body></html>
        """
        managed.webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/lp"))
        let loadDeadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        // Explicitly enable low-power policy on the live page so the test is deterministic
        // even when the test host has Low Power Mode disabled.
        managed.applyLowPowerVideoMode(true)
        try? await Task.sleep(for: .milliseconds(50))

        // Dynamically append an autoplay video whose `play()` rejects with NotAllowedError.
        // Note: in WKContentWorld.defaultClient, `probeAutoplay` calls `v.play()` on the
        // native prototype; simulate rejection by overriding HTMLMediaElement.prototype.play
        // in the isolated world where our policy runs.
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            managed.webView.evaluateJavaScript(
                """
                (() => {
                    const orig = HTMLMediaElement.prototype.play;
                    let calls = 0;
                    HTMLMediaElement.prototype.play = function() {
                        calls += 1;
                        if (calls === 1) {
                            return Promise.reject(Object.assign(new Error('not allowed'), { name: 'NotAllowedError' }));
                        }
                        return orig.apply(this, arguments);
                    };
                    const v = document.createElement('video');
                    v.id = 'lp-avatar';
                    v.setAttribute('autoplay', '');
                    v.setAttribute('loop', '');
                    v.setAttribute('playsinline', '');
                    v.muted = true;
                    document.body.appendChild(v);
                })();
                """,
                in: nil,
                in: .defaultClient
            ) { _ in
                continuation.resume()
            }
        }

        // Wait for the low-power script to strip `autoplay` on NotAllowedError
        var hasAutoplay: String?
        let stripDeadline = Date().addingTimeInterval(2.5)
        while Date() < stripDeadline {
            hasAutoplay = try? await managed.evaluateJSInPageWorld(
                "String(document.getElementById('lp-avatar').hasAttribute('autoplay'))"
            )
            if hasAutoplay == "false" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(hasAutoplay == "false")

        let hasControls = try? await managed.evaluateJSInPageWorld(
            "String(document.getElementById('lp-avatar').hasAttribute('controls'))"
        )
        #expect(hasControls == "false")

        let pendingCount: String? = await withCheckedContinuation { continuation in
            managed.webView.evaluateJavaScript(
                "String(window.__archVideoPolicy?.pendingCount() ?? -1)",
                in: nil,
                in: .defaultClient
            ) { result in
                if case .success(let value) = result {
                    continuation.resume(returning: value as? String)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        #expect(pendingCount == "1")
    }

    @MainActor
    @Test("ManagedWebTab enables Navigation API in main frame and sandboxed preview iframes (#4)")
    func enablesNavigationAPIInMainFrameAndSandboxedIframe() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-nav-api-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Navigation API Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)

        let html = """
        <!doctype html><html><body>
        <iframe id="preview" sandbox="allow-scripts" srcdoc="<script>
        let guardInstalled = false;
        try {
            if (window.navigation && typeof window.navigation.addEventListener === 'function') {
                window.navigation.addEventListener('navigate', (e) => e.preventDefault());
                guardInstalled = true;
            }
        } catch (_) {}
        parent.postMessage({ type: 'nav-check', guardInstalled }, '*');
        </script>"></iframe>
        <script>
        window.__iframeNavResult = 'pending';
        window.addEventListener('message', (e) => {
            if (e.data && e.data.type === 'nav-check') {
                window.__iframeNavResult = String(e.data.guardInstalled);
            }
        });
        </script>
        </body></html>
        """
        managed.webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/chat"))

        var mainHasNav: String?
        var iframeGuard: String?
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            mainHasNav = try? await managed.evaluateJSInPageWorld(
                "String(Boolean(window.navigation && typeof window.navigation.addEventListener === 'function'))"
            )
            iframeGuard = try? await managed.evaluateJSInPageWorld("window.__iframeNavResult")
            if mainHasNav == "true" && iframeGuard == "true" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(mainHasNav == "true")
        #expect(iframeGuard == "true")
    }

    @MainActor
    @Test("Deep Page Suspend respects grace period on background switch and is skipped during prewarm (#64)")
    func deepPageSuspendGraceProtectsSPAHydration() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-deep-grace-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        var spi = ExperimentalEngineSettings()
        spi.masterSPIEnabled = true
        spi.enableDeepPageSuspend = true

        let tab = BrowserTab(title: "Muse", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>SPA shell</body></html>", baseURL: URL(string: "https://muse.ai/"))
        let deadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(managed.hasSettledInitialLoad)

        // 1. Prewarm parking disables Deep Page Suspend entirely
        managed.setBackgroundPowerState(true, settings: spi, isAudible: false, allowDeepPageSuspend: false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // 2. Normal background switch with grace period keeps page awake immediately
        managed.setBackgroundPowerState(true, settings: spi, isAudible: false, deepSuspendGrace: .milliseconds(400))
        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // 3. Returning to the tab inside the grace window cancels the pending suspend
        managed.setBackgroundPowerState(false, settings: spi)
        try? await Task.sleep(for: .milliseconds(550))
        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // 休眠待ちの途中で音声が始まった場合は古い予約を取り消す。
        managed.setBackgroundPowerState(true, settings: spi, isAudible: false, deepSuspendGrace: .milliseconds(70))
        managed.setBackgroundPowerState(true, settings: spi, isAudible: true)
        try? await Task.sleep(for: .milliseconds(160))
        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // 4. Staying backgrounded past the grace window triggers Deep Page Suspend
        managed.setBackgroundPowerState(true, settings: spi, isAudible: false, deepSuspendGrace: .milliseconds(120))
        let suspendDeadline = Date().addingTimeInterval(2.0)
        while !WebKitSPI.isSuspendedOrSuspending(managed.webView) && Date() < suspendDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // Clean resume
        managed.setBackgroundPowerState(false, settings: spi)
        _ = await WebKitSPI.resumePage(managed.webView)
    }

    @MainActor
    @Test("バックグラウンド動画は同じ再生要素を操作し、タブ復帰時に小窓を閉じる")
    func videoActions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Video", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        var ready = false
        managed.onDidFinishLoad = { _, _ in ready = true }
        managed.webView.frame = NSRect(x: 0, y: 0, width: 960, height: 600)
        managed.webView.loadHTMLString("<video width='640' height='360'></video>", baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 where !ready { try await Task.sleep(for: .milliseconds(30)) }
        try #require(ready)
        // 再生状態のみ模擬し、DOMの寸法・通知と表示先は実際のWebKit/AppKitで確認する。
        let result = try await managed.evaluateJSInClientWorld("""
        (() => {
            const v = document.querySelector('video');
            for (const [k,value] of Object.entries({paused:false,readyState:4,videoWidth:640,duration:60,currentTime:55,
                webkitPresentationMode:'inline',webkitSupportsPresentationMode:()=>true,
                webkitSetPresentationMode:mode=>v.webkitPresentationMode=mode,play:async()=>v.paused=false,pause:()=>v.paused=true}))
                Object.defineProperty(v,k,{value,writable:true});
            const act = window.__archVideoAction;
            act('watch');
            const mode = v.webkitPresentationMode;
            act('pause'); act('15'); act('-15');
            const paused = v.paused;
            act('play');
            const resumed = !v.paused;
            act('inline');
            return [mode,v.currentTime,paused,resumed,v.webkitPresentationMode].join(',');
        })()
        """)
        #expect(result == "inline,45,true,true,inline")

        // 一時停止で操作欄を破棄しない。DOMからの削除は一時停止中でも拾う。
        store.handleFullScreenTransitionChanged(inProgress: true)
        store.backgroundVideoID = tab.id
        let state = try await managed.evaluateJSInClientWorld("""
        (() => {
            const v = document.querySelector('video');
            v.webkitSupportsPresentationMode = () => false;
            window.__archVideoAction('watch');
            window.__archVideoAction('pause');
            v.dispatchEvent(new Event('pause'));
            window.__archVideoAction('seek:0.25');
            return [v.currentTime, v.getBoundingClientRect().width, v.style.position].join(',');
        })()
        """)
        #expect(state == "15,640,")
        #expect(store.backgroundVideoID == tab.id)
        #expect(!managed.runtime.isPlayingVideo)
        #expect(store.videoPanel == nil)
        store.handleFullScreenTransitionChanged(inProgress: false)
        let panel = try #require(store.videoPanel)
        let dock = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 112.5))
        store.videoPinned = true
        store.refreshVideoPanel()
        #expect(!panel.isVisible && store.videoPinned)
        store.videoDock = dock
        store.refreshVideoPanel()
        #expect(!panel.isVisible && panel.card.superview === dock)
        #expect(managed.webView.isDescendant(of: dock))
        #expect(managed.webView.frame.size == NSSize(width: 960, height: 600))
        store.isSidebarVisible = false
        store.refreshVideoPanel()
        #expect(panel.isVisible && panel.card.window === panel)
        store.minimizeVideo()
        #expect(!panel.isVisible && store.backgroundVideoID == tab.id)
        store.videoMinimized = false
        store.refreshVideoPanel()
        #expect(panel.isVisible)
        #expect(!panel.styleMask.contains(.titled))
        #expect(panel.standardWindowButton(.closeButton) == nil)
        #expect(panel.contentView?.bounds.size == panel.frame.size)
        _ = try await managed.evaluateJSInClientWorld("document.querySelector('video').remove(); 'done'")
        for _ in 0..<50 where store.backgroundVideoID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.backgroundVideoID == nil && store.videoPanel == nil)
        #expect(!panel.isVisible)
    }

    @MainActor
    @Test("Popup window classification distinguishes OAuth popups from normal target=_blank links (#68)")
    func popupWindowClassification() {
        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .linkActivated,
            requestURL: URL(string: "https://example.com/docs"),
            hasExplicitWidth: false,
            hasExplicitHeight: false
        ) == false)

        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .other,
            requestURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth?gsiwebsdk=gis_attributes"),
            hasExplicitWidth: false,
            hasExplicitHeight: false
        ) == true)

        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .linkActivated,
            requestURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth"),
            hasExplicitWidth: true,
            hasExplicitHeight: true
        ) == true)

        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .linkActivated,
            requestURL: URL(string: "about:blank"),
            hasExplicitWidth: false,
            hasExplicitHeight: false
        ) == true)

        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .other,
            requestURL: nil,
            hasExplicitWidth: false,
            hasExplicitHeight: false
        ) == true)

        // Cmd+クリック / 中クリックはサイズ指定や .other であってもポップアップではなくバックグラウンドタブで開く
        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .other,
            requestURL: URL(string: "https://example.com/article"),
            hasExplicitWidth: true,
            hasExplicitHeight: true,
            opensInBackgroundTab: true
        ) == false)

        #expect(PopupWebViewController.shouldOpenInPopupWindow(
            navigationType: .linkActivated,
            requestURL: URL(string: "https://example.com/article"),
            hasExplicitWidth: false,
            hasExplicitHeight: false,
            opensInBackgroundTab: true
        ) == false)
    }

    @MainActor
    @Test("Cmd-click background tab callback opens a tab without changing the active tab")
    func backgroundTabCallbackKeepsActiveTab() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-bgtab-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let currentTab = store.openTab(url: URL(string: "https://example.com/current")!, activate: true)
        let tabCountBefore = store.activeSpace.tabs.count
        let managed = store.ensureManagedTab(for: currentTab, in: store.activeSpace)

        let bgURL = URL(string: "https://example.com/background")!
        managed.onOpenBackgroundTab?(bgURL, store.activeSpaceID)

        #expect(store.activeTab?.id == currentTab.id)
        let openedTab = store.activeSpace.tabs.first { $0.urlString == bgURL.absoluteString }
        #expect(openedTab != nil)
        #expect(store.activeSpace.tabs.count == tabCountBefore + 1)
        if let openedID = openedTab?.id {
            #expect(store.backgroundOpenedTabPulseIDs.contains(openedID))
            // 短い duration で自動解除されることも確認
            store.triggerBackgroundTabPulse(openedID, duration: .milliseconds(60))
            try? await Task.sleep(for: .milliseconds(160))
            #expect(!store.backgroundOpenedTabPulseIDs.contains(openedID))
        }
    }

    @MainActor
    @Test("JS window.open (direct URL and about:blank redirect) after Cmd/middle-click opens background tab instead of popup window")
    func jsWindowOpenAfterBackgroundGestureOpensBackgroundTab() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-js-bgtab-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let currentTab = store.openTab(url: URL(string: "https://github.com/tndd/arch")!, activate: true)
        let managed = store.ensureManagedTab(for: currentTab, in: store.activeSpace)
        managed.presentPopupsVisibly = false

        var backgroundURLs: [URL] = []
        var foregroundURLs: [URL] = []
        managed.onOpenBackgroundTab = { url, _ in backgroundURLs.append(url) }
        managed.onOpenNewTab = { url, _ in foregroundURLs.append(url) }

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        let html = """
        <html><body>
        <script>
        window.__openDirect = () => {
            window.open('https://github.com/tndd/sizuku_storage', '_blank', 'noopener,noreferrer');
            return 'ok';
        };
        window.__openTwoStep = () => {
            const w = window.open('', '_blank');
            if (w) { w.location.href = 'https://github.com/tndd/signals-studio'; }
            return w ? 'ok' : 'nil';
        };
        </script>
        </body></html>
        """
        managed.webView.loadHTMLString(html, baseURL: URL(string: "https://github.com/tndd/arch"))

        let loadDeadline = Date().addingTimeInterval(10.0)
        while !finished && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(finished)

        guard let archWV = managed.webView as? ArchWebView else {
            Issue.record("Expected ArchWebView")
            return
        }

        // 1) GitHub の Switch repository 等のように JS の window.open(url, '_blank') を呼ぶケース
        archWV.recordBackgroundOpenGesture()
        _ = try? await managed.evaluateJSInPageWorld("window.__openDirect()")
        let directDeadline = Date().addingTimeInterval(3.0)
        while backgroundURLs.isEmpty && Date() < directDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(backgroundURLs.contains(URL(string: "https://github.com/tndd/sizuku_storage")!))
        #expect(foregroundURLs.isEmpty)
        #expect(managed.openPopups.isEmpty)

        // 2) `const w = window.open('', '_blank'); w.location = url;` の二段階遷移ケース
        archWV.recordBackgroundOpenGesture()
        _ = try? await managed.evaluateJSInPageWorld("window.__openTwoStep()")
        let twoStepDeadline = Date().addingTimeInterval(3.0)
        while backgroundURLs.count < 2 && Date() < twoStepDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(backgroundURLs.contains(URL(string: "https://github.com/tndd/signals-studio")!))
        #expect(foregroundURLs.isEmpty)
        #expect(managed.openPopups.isEmpty)

        // 3) 通常クリックでジェスチャがクリアされた後は OAuth ポップアップ判定を維持する
        archWV.clearBackgroundOpenGesture()
        #expect(!archWV.hasRecentBackgroundOpenGesture())
    }

    @MainActor
    @Test("Tab pulse triggers on background open, normal navigation, reload, pin/mute, and clears on delete")
    func tabPulseTriggersOnAllStateChanges() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-tabpulse-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)

        // 1) 通常タブ作成でパルスが発火
        let tab = store.openTab(url: URL(string: "https://example.com/start")!, activate: true)
        let tokenAfterOpen = store.tabPulseToken(for: tab.id)
        #expect(tokenAfterOpen == 1)
        #expect(store.isTabPulseActive(tab.id))

        // 2) 通常画面遷移（URL 変更）でパルスが再発火（コアレス間隔後に確認）
        try? await Task.sleep(for: .milliseconds(340))
        store.navigateActiveTab(to: "https://example.com/next")
        let tokenAfterNavigate = store.tabPulseToken(for: tab.id)
        #expect(tokenAfterNavigate > tokenAfterOpen)
        #expect(store.isTabPulseActive(tab.id))

        // 3) 状態変更（ミュート・ピン留め・リネーム）でも毎回トークンが進む
        store.setTabMuted(tab.id, muted: true)
        let tokenAfterMute = store.tabPulseToken(for: tab.id)
        #expect(tokenAfterMute == tokenAfterNavigate + 1)

        store.togglePin(tabID: tab.id)
        let tokenAfterPin = store.tabPulseToken(for: tab.id)
        #expect(tokenAfterPin == tokenAfterMute + 1)

        store.renameTab(id: tab.id, title: "Renamed")
        let tokenAfterRename = store.tabPulseToken(for: tab.id)
        #expect(tokenAfterRename == tokenAfterPin + 1)

        // 4) タブ削除でパルス状態がクリーンアップされる
        store.deleteTab(tab.id)
        #expect(store.tabPulseToken(for: tab.id) == 0)
        #expect(!store.isTabPulseActive(tab.id))
    }

    @MainActor
    @Test("Child popup preserves window.opener postMessage and closes via window.close() (#68)")
    func oauthPopupPreservesOpenerAndCloses() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-popup-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "OAuth Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.presentPopupsVisibly = false

        var openedSidebarTabURL: URL?
        managed.onOpenNewTab = { url, _ in openedSidebarTabURL = url }

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        let openerHTML = """
        <html><body>
        <script>
        window.__oauthResult = 'pending';
        window.addEventListener('message', (e) => { window.__oauthResult = String(e.data); });
        window.__openPopup = () => {
            const w = window.open('about:blank', 'oauth_popup', 'width=480,height=600');
            if (!w) { window.__oauthResult = 'blocked'; return 'blocked'; }
            w.document.open();
            w.document.write('<script>window.opener.postMessage("oauth-ok", "*"); window.close();<\\/script>');
            w.document.close();
            return 'opened';
        };
        </script>
        </body></html>
        """
        managed.webView.loadHTMLString(openerHTML, baseURL: URL(string: "https://claude.ai/login"))

        let loadDeadline = Date().addingTimeInterval(10.0)
        while !finished && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(finished)

        let openResult = try? await managed.evaluateJSInPageWorld("window.__openPopup()")
        #expect(openResult == "opened")
        #expect(openedSidebarTabURL == nil)

        var oauthResult: String?
        let resultDeadline = Date().addingTimeInterval(5.0)
        while Date() < resultDeadline {
            oauthResult = try? await managed.evaluateJSInPageWorld("window.__oauthResult")
            if oauthResult == "oauth-ok" && managed.openPopups.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(oauthResult == "oauth-ok")
        #expect(managed.openPopups.isEmpty)
    }

    @MainActor
    @Test("子窓のパスキー依頼は子窓へ返し、子窓からさらに開いた窓も opener を保つ (#179)")
    func popupRequestsStayWithTheirWindow() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-popup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = BrowserStore(stateFileURL: tempDir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Popup", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.presentPopupsVisibly = false
        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        var received: WebAuthnGetRequest?
        managed.onWebAuthnGet = { received = $0 }
        var favicons = 0
        managed.onFaviconChanged = { _, _ in favicons += 1 }
        managed.webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://claude.ai/login"))
        let loadDeadline = Date().addingTimeInterval(10)
        while !finished && Date() < loadDeadline { try? await Task.sleep(for: .milliseconds(30)) }
        try #require(finished)

        _ = try await managed.evaluateJSInPageWorld(
            "window.__child = window.open('about:blank', 'a', 'width=480,height=600'); 'ok'")
        let child = try #require(managed.openPopups.first).webView
        let favicon = favicons
        _ = try await child.callAsyncJavaScript("""
            window.__archWebAuthnResolve = (id) => { window.__resolved = id; };
            window.webkit.messageHandlers.archFavicon.postMessage({host: "example.com", href: "https://example.com/i.png"});
            window.webkit.messageHandlers.archWebAuthn.postMessage(
                {action: "get", requestId: "child-1", origin: "https://claude.ai", rpId: "claude.ai", challenge: "AA"});
            """, contentWorld: .defaultClient)
        let requestDeadline = Date().addingTimeInterval(5)
        while received == nil && Date() < requestDeadline { try? await Task.sleep(for: .milliseconds(30)) }
        let request = try #require(received)
        #expect(favicons == favicon)

        managed.resolveWebAuthnRequest(requestId: request.id, resultJSON: #"{"fallback":true}"#)
        var resolved: String?
        let resolveDeadline = Date().addingTimeInterval(5)
        while resolved == nil && Date() < resolveDeadline {
            resolved = try? await child.callAsyncJavaScript(
                "return window.__resolved", contentWorld: .defaultClient) as? String
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(resolved == "child-1")

        _ = try await child.callAsyncJavaScript(
            "window.open('about:blank', 'b', 'width=400,height=500'); return true", contentWorld: .page)
        let nestedDeadline = Date().addingTimeInterval(5)
        while managed.openPopups.count < 2 && Date() < nestedDeadline { try? await Task.sleep(for: .milliseconds(30)) }
        try #require(managed.openPopups.count == 2)
        let hasOpener = try await managed.openPopups[1].webView.callAsyncJavaScript(
            "return window.opener !== null", contentWorld: .page) as? Bool
        #expect(hasOpener == true)
    }

    @MainActor
    @Test("inactiveSchedulingPolicy stays .none through initial load and hydration grace before promoting (#70, #99)")
    func inactiveSchedulingPolicyHydrationGrace() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-hydration-grace-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        var spi = ExperimentalEngineSettings()
        spi.masterSPIEnabled = true
        spi.inactiveSchedulingPolicy = .suspend
        spi.enableNearSuspendedAssertions = true
        spi.enableDeepPageSuspend = true
        store.experimentalSettings = spi

        let tab = BrowserTab(title: "Muse", urlString: "https://example.com/")
        let config = TabEngineConfiguration(experimentalSettings: spi)
        let managed = ManagedWebTab(
            tab: tab,
            space: store.activeSpace,
            configuration: config,
            autoStartLoad: false
        )
        managed.hydrationGraceDelay = .milliseconds(250)
        #expect(managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none)
        #expect(!managed.hasCompletedHydrationGrace)
        #expect(!managed.isReadyForBackgroundThrottling)

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>SPA Shell</body></html>", baseURL: URL(string: "https://muse.ai/"))
        let loadDeadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(managed.hasSettledInitialLoad)
        #expect(!managed.hasCompletedHydrationGrace)
        #expect(!managed.isReadyForBackgroundThrottling)
        #expect(managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none)

        // Calling applyExperimentalSettings or backgrounding while inside grace must not promote or suspend.
        managed.applyExperimentalSettings(spi)
        #expect(managed.webView.configuration.preferences.inactiveSchedulingPolicy == .none)
        managed.setBackgroundPowerState(true, settings: spi, deepSuspendGrace: .zero)
        #expect(!WebKitSPI.isSuspendedOrSuspending(managed.webView))

        // Wait past hydrationGraceDelay and confirm promotion to .suspend.
        let promoteDeadline = Date().addingTimeInterval(2.0)
        while !managed.hasCompletedHydrationGrace && Date() < promoteDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(managed.hasCompletedHydrationGrace)
        #expect(managed.isReadyForBackgroundThrottling)
        #expect(managed.webView.configuration.preferences.inactiveSchedulingPolicy == .suspend)

        managed.teardown()
    }

    @MainActor
    @Test("scheduleInitialLoadOnWindowAttach waits for NSWindow attachment before starting initial load (#99)")
    func scheduleInitialLoadWaitsForWindowAttach() async {
        let space = Space(name: "Test")
        let tab = BrowserTab(title: "Muse", urlString: "about:blank")
        let managed = ManagedWebTab(
            tab: tab,
            space: space,
            configuration: TabEngineConfiguration(),
            autoStartLoad: false
        )

        managed.scheduleInitialLoadOnWindowAttach(fallbackDelay: .seconds(5))
        // Still detached from any NSWindow -> load has not started yet.
        #expect(!managed.didStartInitialLoad)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 640)
        window.contentView?.addSubview(host)

        // Attaching into the live window triggers initial load immediately with window != nil.
        host.displayWebView(managed.webView)
        #expect(managed.webView.window === window)
        #expect(managed.didStartInitialLoad)

        managed.teardown()
    }

    @MainActor
    @Test("OpaqueWebHostNSView restores WKWebView firstResponder on tab switch without stealing from native text fields (#91)")
    func restoresWebViewFirstResponderWithoutStealingNativeTextInput() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = OpaqueWebHostNSView(cornerRadius: 8)
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        let nativeField = NSTextField(frame: NSRect(x: 620, y: 20, width: 150, height: 24))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        container.addSubview(host)
        container.addSubview(nativeField)
        window.contentView = container

        let wvA = ArchWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let wvB = ArchWebView(frame: .zero, configuration: WKWebViewConfiguration())

        host.displayWebView(wvA)
        #expect(window.firstResponder === wvA || (window.firstResponder as? NSView)?.isDescendant(of: wvA) == true)

        // Switching to wvB transfers firstResponder from hidden wvA to visible wvB
        host.displayWebView(wvB)
        #expect(window.firstResponder === wvB || (window.firstResponder as? NSView)?.isDescendant(of: wvB) == true)

        // When a visible native text field (e.g. CommandBar/FindBar) holds focus, switching tabs must not steal it
        window.makeFirstResponder(nativeField)
        let nativeEditor = window.firstResponder
        host.displayWebView(wvA)
        #expect(window.firstResponder === nativeEditor)
    }

    @MainActor
    @Test("Cold-start transient timeout classification identifies retryable timeouts without retrying non-transient errors (#90)")
    func coldStartTransientTimeoutClassification() {
        let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let connLost = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        let notFoundHost = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)

        #expect(ManagedWebTab.isTransientColdStartLoadError(timedOut))
        #expect(ManagedWebTab.isTransientColdStartLoadError(connLost))
        #expect(!ManagedWebTab.isTransientColdStartLoadError(notFoundHost))
        #expect(!ManagedWebTab.isTransientColdStartLoadError(cancelled))
    }

    @MainActor
    @Test("TabLoadError classifies offline, DNS, SSL errors, ignores cancellations, and clears on reload success (#79)")
    func loadErrorStateRecordsAndClearsOnReload() async {
        let sampleURL = URL(string: "https://offline.invalid/page")!

        // Cancelled & WebKit policy-interrupt errors must not surface an error page
        #expect(TabLoadError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), failingURL: sampleURL) == nil)
        #expect(TabLoadError.from(NSError(domain: "WebKitErrorDomain", code: 102), failingURL: sampleURL) == nil)

        // Offline, DNS, SSL classification
        let offline = TabLoadError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet), failingURL: sampleURL)
        #expect(offline?.code == NSURLErrorNotConnectedToInternet)
        #expect(offline?.iconName == "wifi.slash")

        let dns = TabLoadError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost), failingURL: sampleURL)
        #expect(dns?.code == NSURLErrorCannotFindHost)
        #expect(dns?.url == sampleURL)

        let ssl = TabLoadError.from(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted), failingURL: sampleURL)
        #expect(ssl?.code == NSURLErrorServerCertificateUntrusted)
        #expect(ssl?.iconName == "lock.trianglebadge.exclamationmark")

        // Full lifecycle on ManagedWebTab: failure sets runtime.loadError -> subsequent load clears it
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-loaderr-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Err", urlString: "https://example.com/")
        let managed = ManagedWebTab(
            tab: tab,
            space: store.activeSpace,
            configuration: TabEngineConfiguration(),
            autoStartLoad: false
        )

        var failedFired = false
        managed.onDidFailLoad = { _ in failedFired = true }
        let dnsErr = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotFindHost,
            userInfo: [
                NSLocalizedDescriptionKey: "A server with the specified hostname could not be found.",
                NSURLErrorFailingURLErrorKey: sampleURL
            ]
        )
        managed.webView(managed.webView, didFailProvisionalNavigation: nil, withError: dnsErr)
        #expect(failedFired)
        #expect(managed.runtime.loadError?.code == NSURLErrorCannotFindHost)
        #expect(managed.runtime.loadError?.url == sampleURL)

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>Recovered</body></html>", baseURL: URL(string: "https://example.com/"))
        let deadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(finished)
        #expect(managed.runtime.loadError == nil)

        managed.teardown()
    }

    @MainActor
    @Test("window.prompt() returns user input or null on cancel and HTTP Basic/Digest challenges route cleanly (#80)")
    func jsPromptAndHTTPAuthChallengeRouting() async {
        // 1. Auth challenge routing classification
        let basic = WebDialogPresenter.classifyAuthChallenge(
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic,
            host: "staging.example.com",
            realm: "Admin"
        )
        #expect(basic == .presentHTTPAuthDialog(host: "staging.example.com", realm: "Admin", method: NSURLAuthenticationMethodHTTPBasic))

        let digest = WebDialogPresenter.classifyAuthChallenge(
            authenticationMethod: NSURLAuthenticationMethodHTTPDigest,
            host: "intranet.example.com",
            realm: "Staff"
        )
        #expect(digest == .presentHTTPAuthDialog(host: "intranet.example.com", realm: "Staff", method: NSURLAuthenticationMethodHTTPDigest))

        let serverTrust = WebDialogPresenter.classifyAuthChallenge(
            authenticationMethod: NSURLAuthenticationMethodServerTrust,
            host: "example.com",
            realm: nil
        )
        #expect(serverTrust == .performDefaultHandling)

        // 2. Live URLAuthenticationChallenge resolution (submit credentials, cancel, and default handling)
        let basicSpace = URLProtectionSpace(
            host: "staging.example.com",
            port: 443,
            protocol: "https",
            realm: "Admin",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let basicChallenge = URLAuthenticationChallenge(
            protectionSpace: basicSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthChallengeSender()
        )
        let (acceptDisp, acceptCred) = await WebDialogPresenter.resolveAuthChallenge(
            basicChallenge,
            in: nil,
            customPresenter: { host, realm, failures in
                #expect(host == "staging.example.com")
                #expect(realm == "Admin")
                #expect(failures == 0)
                return HTTPAuthCredentials(username: "alice", password: "secret")
            }
        )
        #expect(acceptDisp == .useCredential)
        #expect(acceptCred?.user == "alice")
        #expect(acceptCred?.password == "secret")

        let (cancelDisp, cancelCred) = await WebDialogPresenter.resolveAuthChallenge(
            basicChallenge,
            in: nil,
            customPresenter: { _, _, _ in nil }
        )
        #expect(cancelDisp == .cancelAuthenticationChallenge)
        #expect(cancelCred == nil)

        let trustSpace = URLProtectionSpace(
            host: "example.com",
            port: 443,
            protocol: "https",
            realm: nil,
            authenticationMethod: NSURLAuthenticationMethodServerTrust
        )
        let trustChallenge = URLAuthenticationChallenge(
            protectionSpace: trustSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthChallengeSender()
        )
        let (trustDisp, trustCred) = await WebDialogPresenter.resolveAuthChallenge(trustChallenge, in: nil)
        #expect(trustDisp == .performDefaultHandling)
        #expect(trustCred == nil)

        // 3. Real WKWebView window.prompt() submit & cancel
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-prompt-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Prompt", urlString: "")
        let managed = ManagedWebTab(
            tab: tab,
            space: store.activeSpace,
            configuration: TabEngineConfiguration(),
            autoStartLoad: false
        )

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>Prompt test</body></html>", baseURL: URL(string: "https://example.com/"))
        let deadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(finished)

        var capturedPrompt: String?
        var capturedDefault: String?
        managed.jsPromptPresenter = { prompt, defaultText, _ in
            capturedPrompt = prompt
            capturedDefault = defaultText
            return "typed-value"
        }
        let okResult = try? await managed.evaluateJSInPageWorld("window.prompt('Enter name', 'default-name') || ''")
        #expect(capturedPrompt == "Enter name")
        #expect(capturedDefault == "default-name")
        #expect(okResult == "typed-value")

        managed.jsPromptPresenter = { _, _, _ in nil }
        let cancelResult = try? await managed.evaluateJSInPageWorld("window.prompt('Cancel me', 'x') === null ? 'cancelled' : 'not-null'")
        #expect(cancelResult == "cancelled")

        managed.teardown()
    }

    @MainActor
    @Test("Cross-host SSO bounce after initial didFinish resets initial-load protection for target SPA (#130)")
    func crossHostBounceResetsInitialLoadProtection() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-muse-bounce-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        var exp = ExperimentalEngineSettings()
        exp.masterSPIEnabled = true
        exp.enableEscalatingTimerThrottling = true
        exp.enableDeepPageSuspend = true
        let tab = BrowserTab(title: "Muse", urlString: "https://muse.ai/")
        let managed = ManagedWebTab(
            tab: tab,
            space: store.activeSpace,
            configuration: TabEngineConfiguration(experimentalSettings: exp),
            autoStartLoad: false
        )
        defer { managed.teardown() }
        managed.hydrationGraceDelay = .seconds(5)
        managed.initialLoadStartedAt = ContinuousClock.now

        // 1. 中間リダイレクト先 (facebook.com) が didCommit → didFinish して一旦 settled になる
        var firstFinished = false
        managed.onDidFinishLoad = { _, _ in firstFinished = true }
        managed.webView.loadHTMLString("<html><body>redirect</body></html>", baseURL: URL(string: "https://www.facebook.com/aymh/redirect-cycle")!)
        let d1 = Date().addingTimeInterval(2.5)
        while !firstFinished && Date() < d1 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(managed.hasSettledInitialLoad == true)
        #expect(managed.lastCommittedHost == "www.facebook.com")

        // 2. 本遷移先 (muse.ai) が didCommit した瞬間に初期ロード保護がリセットされ、didFinish で再度完了する
        var sawResetAtCommit = false
        var secondFinished = false
        managed.onDidCommitNavigation = { _, _ in
            sawResetAtCommit = !managed.hasSettledInitialLoad
        }
        managed.onDidFinishLoad = { _, _ in secondFinished = true }
        managed.webView.loadHTMLString("<html><body>muse app</body></html>", baseURL: URL(string: "https://muse.ai/?aymh_complete=1")!)
        let d2 = Date().addingTimeInterval(2.5)
        while !secondFinished && Date() < d2 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(sawResetAtCommit)
        #expect(managed.hasSettledInitialLoad == true)
        #expect(managed.lastCommittedHost == "muse.ai")
        #expect(managed.crossHostProtectionResetCount == 1)
    }

    @MainActor
    @Test("NavigationRetryController cancels pending retries on provisional start, user navigation, and commit while enforcing caps (#149)")
    func navigationRetryControllerLifecycleAndCancellation() async throws {
        let controller = NavigationRetryController(
            maxColdStartRetries: 1,
            maxTransientProxyRetries: 2,
            coldStartRetryDelay: .milliseconds(40),
            transientProxyRetryDelay: .milliseconds(40),
            cancelledLoadRecoveryDelay: .milliseconds(40)
        )

        // 1. Provisional navigation starting while a retry is pending cancels stale retry and resets proxy count.
        var firedStaleProxy = false
        var firedStaleColdStart = false
        #expect(controller.scheduleTransientProxyRetry { firedStaleProxy = true } == 1)
        #expect(controller.scheduleColdStartRetry { firedStaleColdStart = true } == 1)
        #expect(controller.hasPendingTransientProxyRetry)
        #expect(controller.hasPendingColdStartRetry)
        controller.onProvisionalNavigationStarted()
        #expect(!controller.hasPendingTransientProxyRetry)
        #expect(!controller.hasPendingColdStartRetry)
        #expect(controller.transientProxyRetryCount == 0)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!firedStaleProxy)
        #expect(!firedStaleColdStart)

        // 2. Fired retry followed by provisional start keeps proxy count so cap (max=2) is respected.
        var proxyFires = 0
        // CI ではメインアクターの再開が遅れるため、固定時間ではなく発火を待つ。
        func waitForProxyFires(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while proxyFires < count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(controller.scheduleTransientProxyRetry { proxyFires += 1 } == 1)
        try await waitForProxyFires(1)
        #expect(proxyFires == 1)
        #expect(!controller.hasPendingTransientProxyRetry)
        controller.onProvisionalNavigationStarted()
        #expect(controller.transientProxyRetryCount == 1)

        #expect(controller.scheduleTransientProxyRetry { proxyFires += 1 } == 2)
        try await waitForProxyFires(2)
        #expect(proxyFires == 2)
        // Third attempt must be denied before commit.
        #expect(controller.scheduleTransientProxyRetry { proxyFires += 1 } == nil)

        // 3. Commit resets transient proxy retry budget.
        controller.onNavigationCommitted()
        #expect(controller.transientProxyRetryCount == 0)

        // 4. User navigation cancels pending proxy retry + cancelled-load recovery.
        var firedAfterUserNav = false
        var recoveredAfterUserNav = false
        #expect(controller.scheduleTransientProxyRetry { firedAfterUserNav = true } == 1)
        controller.scheduleCancelledLoadRecovery { recoveredAfterUserNav = true }
        controller.cancelForUserNavigation()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!firedAfterUserNav)
        #expect(!recoveredAfterUserNav)
        #expect(controller.transientProxyRetryCount == 0)
    }

    @MainActor
    @Test("ManagedWebTab.load and stopLoading cancel pending automatic retry tasks so stale URLs cannot overwrite (#149)")
    func managedWebTabManualNavigationCancelsPendingRetry() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-retry-cancel-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "RetryCancel", urlString: "")
        let managed = ManagedWebTab(tab: tab, space: store.activeSpace, configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { managed.teardown() }

        var staleRetryRan = false
        _ = managed.retryController.scheduleTransientProxyRetry { staleRetryRan = true }
        #expect(managed.retryController.hasPendingTransientProxyRetry)
        managed.stopLoading()
        #expect(!managed.retryController.hasPendingTransientProxyRetry)

        _ = managed.retryController.scheduleTransientProxyRetry { staleRetryRan = true }
        #expect(managed.retryController.hasPendingTransientProxyRetry)
        managed.load(url: URL(string: "about:blank")!)
        #expect(!managed.retryController.hasPendingTransientProxyRetry)

        try await Task.sleep(for: .milliseconds(320))
        #expect(!staleRetryRan)
    }
}

private final class DummyAuthChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
