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
    let coordinator = WindowChromeConfigurator(onFullScreenTransitionChanged: {
        store.handleFullScreenTransitionChanged(inProgress: $0)
    }).makeCoordinator()
    coordinator.configureIfNeeded(window: window, isWindowTranslucent: true)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.activate(ignoringOtherApps: true)
    window.title = "Arch  •  動画プレイヤー右下の全画面ボタンを検証"
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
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
    if remote != nil {
        let web = managed.webView
        // ウィンドウの緑ボタンとは別に、YouTube 自身の右下のボタンを押す。
        try await Task.sleep(for: .seconds(2))
        // WebKit が仮の変換を登録した直後ではなく、そのフレームの補正後に読む。
        var scales: [CGFloat] = []
        var exitScales: [CGFloat] = []
        var entryTransform: CATransform3D?
        var exitTransform: CATransform3D?
        let sampler = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 2_100_000) { _, _ in
            MainActor.assumeIsolated {
                guard let layer = web.superview?.layer,
                      let animation = layer.animation(forKey: "fullscreen") as? CABasicAnimation,
                      animation.keyPath == "transform", animation.speed > 0,
                      let value = layer.presentation()?.transform.m11 else { return }
                if let from = animation.fromValue as? NSValue, animation.toValue == nil {
                    scales.append(value)
                    entryTransform = from.caTransform3DValue
                } else if let to = animation.toValue as? NSValue, animation.fromValue == nil {
                    exitScales.append(value)
                    exitTransform = to.caTransform3DValue
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), sampler, .commonModes)
        defer { CFRunLoopObserverInvalidate(sampler) }
        // DOM の click() は使わず、プレイヤー上でポインタを動かして右下の実ボタンを押す。
        func mouse(_ type: NSEvent.EventType, at local: NSPoint) throws {
            let window = try #require(web.window)
            let point = web.convert(local, to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0))
            // swift test のヘルパーはキーウィンドウを取れないため、同じイベントを対象へ直接渡す。
            if window.isKeyWindow {
                window.sendEvent(event)
            } else {
                switch type {
                case .mouseMoved: web.mouseMoved(with: event)
                case .leftMouseDown: web.mouseDown(with: event)
                case .leftMouseUp: web.mouseUp(with: event)
                default: break
                }
            }
        }
        let center = NSPoint(x: web.bounds.midX, y: web.bounds.midY)
        try mouse(.mouseMoved, at: center)
        try await Task.sleep(for: .milliseconds(500))
        let position = try await managed.evaluateJSInClientWorld("""
            (() => {
                const button = document.querySelector('#movie_player .ytp-fullscreen-button');
                if (!button) return '';
                const r = button.getBoundingClientRect();
                button.addEventListener('click', e => window.__qaVideoClick = e.isTrusted, true);
                return [r.x+r.width/2,r.y+r.height/2].join(',');
            })()
            """)
        let xy = (position ?? "").split(separator: ",").compactMap { Double($0) }
        try #require(xy.count == 2)
        let target = NSPoint(x: xy[0], y: xy[1])
        let ring = CALayer()
        ring.bounds = CGRect(x: 0, y: 0, width: 46, height: 46)
        ring.cornerRadius = 23
        ring.borderColor = NSColor.systemYellow.cgColor
        ring.borderWidth = 3
        ring.zPosition = 20
        host.layer?.addSublayer(ring)
        for i in 0...45 {
            let t = CGFloat(i) / 45
            let p = NSPoint(x: center.x + (target.x-center.x)*t, y: center.y + (target.y-center.y)*t)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.position = web.convert(p, to: host)
            CATransaction.commit()
            try mouse(.mouseMoved, at: p)
            try await Task.sleep(for: .milliseconds(24))
        }
        try await Task.sleep(for: .milliseconds(850))
        let hit = try await managed.evaluateJSInClientWorld("""
            String(!!document.elementFromPoint(\(target.x),\(target.y))?.closest('.ytp-fullscreen-button'))
            """)
        print("YouTube 右下", target, "前面", window.isKeyWindow && NSApp.isActive)
        try #require(hit == "true")
        ring.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.45).cgColor
        try mouse(.leftMouseDown, at: target)
        try await Task.sleep(for: .milliseconds(160))
        try mouse(.leftMouseUp, at: target)
        ring.removeFromSuperlayer()
        for _ in 0..<180 {
            if web.fullscreenState == .inFullscreen { break }
            try await Task.sleep(for: .milliseconds(16))
        }
        let trusted = try await managed.evaluateJSInClientWorld("String(window.__qaVideoClick)")
        try #require(trusted == "true")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            print("全画面の拡大率", scales.count, scales.first ?? 0, scales.last ?? 0)
            #expect(scales.count > 2)
            #expect(scales.allSatisfy { $0.isFinite && $0 > 0 && $0 <= 1.001 })
            #expect(zip(scales, scales.dropFirst()).allSatisfy { $0 <= $1 + 0.001 })
            #expect((scales.first ?? 1) < 0.9 && (scales.last ?? 0) > 0.97)
        }
        try #require(web.fullscreenState == .inFullscreen)
        try await Task.sleep(for: .seconds(3))
        try mouse(.mouseMoved, at: NSPoint(x: web.bounds.midX, y: web.bounds.midY))
        try await Task.sleep(for: .milliseconds(300))
        let exitPosition = try await managed.evaluateJSInClientWorld("""
            (() => {
                const button = document.querySelector('#movie_player .ytp-fullscreen-button');
                if (!button) return '';
                const r = button.getBoundingClientRect();
                button.addEventListener('click', e => window.__qaVideoExit = e.isTrusted, true);
                return [r.x+r.width/2,r.y+r.height/2].join(',');
            })()
            """)
        let exitXY = (exitPosition ?? "").split(separator: ",").compactMap { Double($0) }
        try #require(exitXY.count == 2)
        let exitTarget = NSPoint(x: exitXY[0], y: exitXY[1])
        try mouse(.mouseMoved, at: exitTarget)
        try await Task.sleep(for: .milliseconds(300))
        try mouse(.leftMouseDown, at: exitTarget)
        try await Task.sleep(for: .milliseconds(120))
        try mouse(.leftMouseUp, at: exitTarget)
        try await Task.sleep(for: .milliseconds(1500))
        let trustedExit = try await managed.evaluateJSInClientWorld("String(window.__qaVideoExit)")
        try #require(trustedExit == "true")
        try #require(web.fullscreenState == .notInFullscreen)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            print("全画面の縮小率", exitScales.count, exitScales.first ?? 0, exitScales.last ?? 0)
            #expect(exitScales.count > 2)
            #expect(zip(exitScales, exitScales.dropFirst()).allSatisfy { $0 >= $1 - 0.001 })
            #expect((exitScales.first ?? 0) > 0.97 && (exitScales.last ?? 1) < 0.9)
            let entry = try #require(entryTransform)
            let exit = try #require(exitTransform)
            print("動画への復帰位置", entry.m41, entry.m42, exit.m41, exit.m42)
            #expect(abs(entry.m11 - exit.m11) < 0.001)
            // 全画面ウィンドウのアンカー・フレームに生じる数ポイントの丸めを許容する。
            #expect(abs(entry.m41 - exit.m41) < 3)
            #expect(abs(entry.m42 - exit.m42) < 3)
        }
    }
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
    print("映像領域", r, "小窓", panel.card.bounds)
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
    // 固定ボタンの直後、SwiftUIが固定先を挿入するまでの空白期間。
    store.refreshVideoPanel()
    #expect(!panel.isVisible)
    store.videoDock = dock
    store.refreshVideoPanel()
    store.controlBackgroundVideo(.play)
    try await Task.sleep(for: .seconds(1))
    #expect(managed.webView.isDescendant(of: dock))
    #expect((managed.videoMeasurement?.progress ?? 0) > middle.progress)
    dock.removeFromSuperview()
    store.refreshVideoPanel()
    #expect(!panel.isVisible && store.videoPinned)
    host.addSubview(dock)
    store.refreshVideoPanel()
    #expect(!panel.isVisible && managed.webView.isDescendant(of: dock))
    store.minimizeVideo()
    try await Task.sleep(for: .milliseconds(500))
    #expect(managed.runtime.isPlayingVideo)
    store.endBackgroundVideo()
    host.displayWebView(managed.webView)
    #expect(managed.webView.superview === host)
}
