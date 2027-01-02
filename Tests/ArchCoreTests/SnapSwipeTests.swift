import AppKit
import Testing
@preconcurrency import WebKit
@testable import ArchCore

@Suite("重く引いて一気に滑る戻る / 進む")
@MainActor
struct SnapSwipeTests {
    @Test("閾値までは少ししか動かず、超えたら指を離さなくても切り替える")
    func firesAtTheThreshold() throws {
        var progress = SnapSwipeProgress(canGoBack: true, canGoForward: true)
        guard case .pull(let offset) = progress.update(amount: 0.45, phase: .changed) else {
            Issue.record("閾値の手前で切り替わった")
            return
        }
        #expect(offset > 0 && offset < 48)
        #expect(progress.update(amount: SnapSwipeProgress.threshold, phase: .changed) == .fire(.back))
        #expect(progress.update(amount: 0.9, phase: .ended) == .ignore)
    }

    @Test("短く払って標準の判定が通った場合も切り替え、取り消しと行き先なしは戻す")
    func followsTheSystemDecision() {
        var flick = SnapSwipeProgress(canGoBack: true, canGoForward: true)
        #expect(flick.update(amount: -0.2, phase: .ended) == .fire(.forward))
        var cancelled = SnapSwipeProgress(canGoBack: true, canGoForward: true)
        #expect(cancelled.update(amount: 0.2, phase: .cancelled) == .cancel)
        var blocked = SnapSwipeProgress(canGoBack: false, canGoForward: true)
        guard case .pull(let offset) = blocked.update(amount: 0.8, phase: .changed) else {
            Issue.record("行き先がないのに切り替わった")
            return
        }
        #expect(offset < 24)
        #expect(blocked.update(amount: 0.8, phase: .ended) == .cancel)
    }

    @Test("ページが使わなかった横スクロールだけを引き取る", arguments: [
        ("<p>plain</p>", true),
        ("<div style='width:3000px;height:50px'></div>", false),
        ("<div style='overflow-x:auto'><div style='width:3000px;height:280px'></div></div>", false),
        ("<div style='height:300px'></div><script>addEventListener('wheel',e=>e.preventDefault(),{passive:false})</script>", false)
    ])
    func armsOnlyForUnusedScroll(body: String, armed: Bool) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let webView = ArchWebView(frame: window.contentLayoutRect)
        let delegate = WheelDelegate()
        webView.uiDelegate = delegate
        window.contentView = webView
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        // 利用者の「ページ間をスワイプ」の設定に左右されないよう、引き取る状態を直接作る。
        try #require(WebKitSPI.setHorizontalRubberBanding(false, on: webView))
        webView.snapSwipe.activateForTesting()

        webView.loadHTMLString("<!doctype html><body style='margin:0'>\(body)</body>", baseURL: nil)
        await wait { !webView.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        // ウィンドウを持たないイベントの位置は画面座標のまま読まれるので、ページの中を指す。
        let source = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -40, wheel3: 0))
        source.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        source.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        let point = window.convertPoint(toScreen: NSPoint(x: 200, y: 150))
        source.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        let event = try #require(NSEvent(cgEvent: source))
        delegate.received = false
        webView.scrollWheel(with: event)
        await wait(2) { delegate.received }
        #expect(webView.snapSwipe.isArmed == armed)
    }

    @Test("現在のページの画像が届いてから面を重ね、クリックは通し、終われば外す")
    func stageAppearsWithTheCurrentPage() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let webView = ArchWebView(frame: window.contentLayoutRect)
        window.contentView = webView
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        webView.loadHTMLString("<p>page</p>", baseURL: nil)
        await wait { !webView.isLoading }

        let swipe = webView.snapSwipe
        swipe.begin()
        await wait { swipe.hasPageImage }
        swipe.track(amount: 0.3, phase: .changed)
        // 戻る先がないので切り替えず、面だけが少し動く。
        #expect(swipe.isShowingPages)
        #expect(webView.subviews.last?.hitTest(NSPoint(x: 10, y: 10)) == nil)
        swipe.track(amount: 0.9, phase: .ended)
        await wait { !swipe.isShowingPages }
        #expect(!swipe.isShowingPages)
    }

    @Test("閾値を超えると実際に前のページへ戻り、面を外す", arguments: [(DelightLevel.full, true), (DelightLevel.off, false)])
    func navigatesBackThroughTheStore(level: DelightLevel, wanted: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SnapSwipeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.html")
        let second = folder.appendingPathComponent("second.html")
        try "<p>1</p>".write(to: first, atomically: true, encoding: .utf8)
        try "<p>2</p>".write(to: second, atomically: true, encoding: .utf8)

        let store = BrowserStore(
            stateFileURL: folder.appendingPathComponent("state.json"), enableWebKitCompilation: false
        )
        store.updateAppearance { $0.delightLevel = level }
        let tab = store.openTab(url: first)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        defer { store.unloadWebView(for: tab.id) }
        let webView = try #require(managed.webView as? ArchWebView)
        #expect(webView.snapSwipe.isWanted() == wanted)
        guard wanted else { return }

        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        await wait { managed.hasSettledInitialLoad }
        managed.load(url: second)
        await wait { webView.canGoBack && !webView.isLoading }

        webView.snapSwipe.begin()
        webView.snapSwipe.track(amount: 0.6, phase: NSEvent.Phase.changed)
        await wait { webView.url?.lastPathComponent == "first.html" && !webView.snapSwipe.isShowingPages }
        #expect(webView.url?.lastPathComponent == "first.html")
        #expect(!webView.snapSwipe.isShowingPages)
    }

    @Test("読み込みを伴わない移動でも、戻り先の画像が残る")
    func keepsTheImageAcrossSameDocumentNavigation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SnapSwipeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("spa.html")
        try "<body style='background:red'></body>".write(to: file, atomically: true, encoding: .utf8)

        let store = BrowserStore(stateFileURL: folder.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = store.openTab(url: file)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let webView = try #require(managed.webView as? ArchWebView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = OpaqueWebHostNSView()
        host.frame = window.contentLayoutRect
        window.contentView = host
        window.orderFrontRegardless()
        host.displayWebView(webView)
        defer {
            window.orderOut(nil)
            store.unloadWebView(for: tab.id)
        }
        await wait { managed.hasSettledInitialLoad && !webView.isLoading }
        // 表示が落ち着いた後の撮影を待つ。
        try await Task.sleep(for: .milliseconds(900))
        _ = try await webView.evaluateJavaScript("history.pushState({}, '', '#next'); document.body.style.background = 'blue'")
        await wait { webView.canGoBack }
        try await Task.sleep(for: .milliseconds(900))

        let image = try #require(managed.cachedSwipeSnapshot(for: .back))
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2))
        #expect(color.redComponent > 0.8 && color.blueComponent < 0.3)
    }

    @Test("画像がない戻り先は、裏で読み込んで撮っておく")
    func preloadsTheBackPage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SnapSwipeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.html")
        let second = folder.appendingPathComponent("second.html")
        try "<body style='background:red'></body>".write(to: first, atomically: true, encoding: .utf8)
        try "<body style='background:blue'></body>".write(to: second, atomically: true, encoding: .utf8)

        let store = BrowserStore(stateFileURL: folder.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = store.openTab(url: first)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let webView = try #require(managed.webView as? ArchWebView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = OpaqueWebHostNSView()
        host.frame = window.contentLayoutRect
        window.contentView = host
        window.orderFrontRegardless()
        host.displayWebView(webView)
        defer {
            window.orderOut(nil)
            store.unloadWebView(for: tab.id)
        }
        await wait { managed.hasSettledInitialLoad && !webView.isLoading }
        managed.load(url: second)
        await wait { webView.canGoBack && !webView.isLoading }
        try await Task.sleep(for: .milliseconds(900))
        // 再起動後と同じく、履歴はあるが画像がない状態にする。
        managed.snapshotCache.clear()
        managed.preloadBackPageIfNeeded()
        await wait { managed.cachedSwipeSnapshot(for: .back) != nil }

        let image = try #require(managed.cachedSwipeSnapshot(for: .back))
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2))
        #expect(color.redComponent > 0.8 && color.blueComponent < 0.3)
        #expect(webView.url?.lastPathComponent == "second.html")
        await wait { host.subviews.count == 1 }
        #expect(host.subviews.count == 1)
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class WheelDelegate: NSObject, WKUIDelegate {
    var received = false

    @objc(_webView:didNotHandleWheelEvent:)
    func wheelEventNotHandled(_ view: WKWebView, event: NSEvent) {
        received = true
        (view as? ArchWebView)?.snapSwipe.pageDidNotUse(event)
    }
}
