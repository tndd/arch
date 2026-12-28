import AppKit
import Testing
import WebKit
@testable import ArchCore

// 実際のSpaceを切り替えるため、手元で動画ファイルを指定した場合だけ実行する。
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["ARCH_VIDEO_QA"] != nil))
func realVideoWindowTransitions() async throws {
    let source = try #require(ProcessInfo.processInfo.environment["ARCH_VIDEO_QA"])
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let html = dir.appendingPathComponent("index.html")
    try """
    <body style="background:magenta;margin:0">
    <video style="position:absolute;left:80px;top:64px;width:480px;height:270px" autoplay loop src="test.mp4"></video>
    """.write(to: html, atomically: true, encoding: .utf8)
    let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    let tab = BrowserTab(title: "QA", urlString: "")
    store.spaces[store.activeSpaceIndex].tabs.append(tab)
    let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 860, height: 520),
                          styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
    let host = OpaqueWebHostNSView()
    window.contentView = host
    var transitions: [String] = []
    let coordinator = WindowChromeConfigurator(onFullScreenTransitionChanged: {
        store.handleFullScreenTransitionChanged(inProgress: $0)
    }, onDiagnostic: { event, _ in transitions.append(event) }).makeCoordinator()
    coordinator.configureIfNeeded(window: window, isWindowTranslucent: true)
    window.makeKeyAndOrderFront(nil)
    defer {
        store.endBackgroundVideo()
        window.orderOut(nil)
    }
    host.displayWebView(managed.webView)
    let remote = URL(string: source).flatMap { $0.scheme == "https" ? $0 : nil }
    if let remote {
        managed.webView.load(URLRequest(url: remote))
        try await Task.sleep(for: .seconds(4))
    } else {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: dir.appendingPathComponent("test.mp4"))
        managed.webView.loadFileURL(html, allowingReadAccessTo: dir)
    }
    for _ in 0..<100 where managed.webView.isLoading { try await Task.sleep(for: .milliseconds(50)) }
    _ = try await managed.evaluateJSInClientWorld("""
        (()=>{ const v=document.querySelector('video'); if(v){ v.volume=0.01; v.muted=false; v.play().catch(()=>{}); } return 'ok' })()
        """)
    for _ in 0..<50 where !managed.runtime.isPlayingVideo { try await Task.sleep(for: .milliseconds(80)) }
    try #require(managed.runtime.isPlayingVideo)
    for i in 0..<6 {
        window.toggleFullScreen(nil)
        try await Task.sleep(for: .milliseconds(250))
        for _ in 0..<60 where coordinator.isInFullScreenTransition { try await Task.sleep(for: .milliseconds(80)) }
        try #require(!coordinator.isInFullScreenTransition)
        try #require(window.styleMask.contains(.fullScreen) == i.isMultiple(of: 2))
        try #require(!window.ignoresMouseEvents && window.standardWindowButton(.closeButton)?.isEnabled == true)
        try await Task.sleep(for: .milliseconds(300))
    }
    #expect(transitions.filter { $0 == "fullScreenDidEnter" }.count == 3)
    #expect(transitions.filter { $0 == "fullScreenDidExit" }.count == 3)
    #expect(!transitions.contains("fullScreenGuardExpired"))
    let originalSize = managed.webView.frame.size
    store.backgroundVideoID = tab.id
    store.controlBackgroundVideo(.watch)
    store.scheduleVideoPanel(for: tab.id)
    host.displayWebView(nil)
    try await Task.sleep(for: .seconds(1))
    let panel = try #require(store.videoPanel)
    #expect(panel.isVisible && managed.webView.frame.size == originalSize)
    let crop = try #require(managed.videoMeasurement?.crop(in: originalSize))
    if remote == nil { #expect(crop == NSRect(x: 80, y: 64, width: 480, height: 270)) }
    let r = managed.webView.convert(crop, to: panel.card)
    print("QA crop", r, panel.card.bounds, managed.webView.isFlipped)
    #expect(abs(r.width - panel.card.bounds.width) < 1)
    #expect(abs(r.midY - panel.card.bounds.midY) < 1)
    store.controlBackgroundVideo(.pause)
    store.seekBackgroundVideo(to: 0.5)
    try await Task.sleep(for: .milliseconds(400))
    #expect(!managed.runtime.isPlayingVideo)
    let middle = try #require(managed.videoMeasurement)
    #expect(abs(middle.progress - 0.5) < 0.01)
    let dock = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 124))
    host.addSubview(dock)
    store.videoPinned = true
    store.videoDock = dock
    store.refreshVideoPanel()
    store.controlBackgroundVideo(.play)
    try await Task.sleep(for: .seconds(1))
    #expect(managed.webView.isDescendant(of: dock))
    #expect((managed.videoMeasurement?.progress ?? 0) > middle.progress)
    store.minimizeVideo()
    try await Task.sleep(for: .milliseconds(500))
    #expect(managed.runtime.isPlayingVideo)
    store.endBackgroundVideo()
    host.displayWebView(managed.webView)
    #expect(managed.webView.superview === host)
}
