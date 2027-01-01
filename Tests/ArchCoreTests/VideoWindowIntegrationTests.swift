import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import Testing
import WebKit
@testable import ArchCore

// 書き込みの受け口は専用キューで呼ばれる。`@Sendable` を明示しないと、CI の Swift では呼び出し元の隔離を
// 引き継いだとみなされ、実行時の検査で異常終了する (#180)。
private func makeSyntheticMP4(at url: URL, includeAudioTrack: Bool, durationSeconds: Double = 3.0) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let width = 160
    let height = 90
    let fps: Int32 = 15
    let videoSettings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height
    ]
    nonisolated(unsafe) let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    videoInput.expectsMediaDataInRealTime = false
    nonisolated(unsafe) let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: videoInput,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
    )
    writer.add(videoInput)

    nonisolated(unsafe) var audioInput: AVAssetWriterInput?
    if includeAudioTrack {
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        audioInput = input
    }

    writer.startWriting()
    writer.startSession(atSourceTime: .zero)

    let totalFrames = Int(durationSeconds * Double(fps))
    let sampleRate: Double = 44_100
    let samplesPerBuffer = 1024
    let totalSamples = Int(durationSeconds * sampleRate)
    var audioFormat: CMAudioFormatDescription?
    if audioInput != nil {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &audioFormat
        )
    }

    let group = DispatchGroup()
    group.enter()
    nonisolated(unsafe) var frame = 0
    nonisolated(unsafe) var videoFinished = false
    nonisolated(unsafe) let boxVideoInput = videoInput
    nonisolated(unsafe) let boxAdaptor = adaptor
    videoInput.requestMediaDataWhenReady(on: DispatchQueue(label: "dev.arch.test.mp4.video")) { @Sendable in
        while boxVideoInput.isReadyForMoreMediaData && frame < totalFrames {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
            if let buffer = pixelBuffer {
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                    memset(base, Int32((frame * 5) % 255), bytesPerRow * height)
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                boxAdaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
            }
            frame += 1
        }
        if frame >= totalFrames && !videoFinished {
            videoFinished = true
            boxVideoInput.markAsFinished()
            group.leave()
        }
    }

    if let audioInput, let audioFormat {
        group.enter()
        nonisolated(unsafe) var sampleIndex = 0
        nonisolated(unsafe) var audioFinished = false
        nonisolated(unsafe) let boxAudioInput = audioInput
        let fmt = audioFormat
        audioInput.requestMediaDataWhenReady(on: DispatchQueue(label: "dev.arch.test.mp4.audio")) { @Sendable in
            while boxAudioInput.isReadyForMoreMediaData && sampleIndex < totalSamples {
                let count = min(samplesPerBuffer, totalSamples - sampleIndex)
                let byteCount = count * 2
                var blockBuffer: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: byteCount,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: byteCount,
                    flags: 0,
                    blockBufferOut: &blockBuffer
                )
                if let block = blockBuffer {
                    var samples = [Int16](repeating: 0, count: count)
                    for i in 0..<count {
                        let t = Double(sampleIndex + i) / sampleRate
                        samples[i] = Int16(sin(2.0 * .pi * 440.0 * t) * 4000.0)
                    }
                    samples.withUnsafeBytes { raw in
                        _ = CMBlockBufferReplaceDataBytes(
                            with: raw.baseAddress!,
                            blockBuffer: block,
                            offsetIntoDestination: 0,
                            dataLength: byteCount
                        )
                    }
                    var sampleBuffer: CMSampleBuffer?
                    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                        allocator: kCFAllocatorDefault,
                        dataBuffer: block,
                        formatDescription: fmt,
                        sampleCount: count,
                        presentationTimeStamp: CMTime(value: CMTimeValue(sampleIndex), timescale: Int32(sampleRate)),
                        packetDescriptions: nil,
                        sampleBufferOut: &sampleBuffer
                    )
                    if let sampleBuffer {
                        boxAudioInput.append(sampleBuffer)
                    }
                }
                sampleIndex += count
            }
            if sampleIndex >= totalSamples && !audioFinished {
                audioFinished = true
                boxAudioInput.markAsFinished()
                group.leave()
            }
        }
    }

    await withCheckedContinuation { continuation in
        group.notify(queue: .global()) {
            continuation.resume()
        }
    }
    await writer.finishWriting()
    try #require(writer.status == .completed, "AVAssetWriter failed: \(String(describing: writer.error))")
}

@MainActor
@Suite(.serialized)
struct MiniPlayerVisibilityTests {
    @Test func videoWithAudioTrackContinuesPlayingWhenMinimized() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp4 = dir.appendingPathComponent("with-audio.mp4")
        try await makeSyntheticMP4(at: mp4, includeAudioTrack: true, durationSeconds: 4.0)
        let html = dir.appendingPathComponent("index.html")
        try """
        <body style="margin:0">
        <video style="width:320px;height:180px" autoplay loop src="with-audio.mp4"></video>
        </body>
        """.write(to: html, atomically: true, encoding: .utf8)

        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = BrowserTab(title: "AudioVideo", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 640, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let host = OpaqueWebHostNSView()
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer {
            store.endBackgroundVideo()
            window.orderOut(nil)
        }
        host.displayWebView(managed.webView)
        managed.webView.loadFileURL(html, allowingReadAccessTo: dir)
        for _ in 0..<100 where managed.webView.isLoading { try await Task.sleep(for: .milliseconds(40)) }
        _ = try await managed.evaluateJSInClientWorld("""
            (() => { const v = document.querySelector('video'); if (v) { v.volume = 0.001; v.muted = false; v.play().catch(()=>{}); } return 'ok'; })()
            """)
        for _ in 0..<50 where !managed.runtime.isPlayingVideo { try await Task.sleep(for: .milliseconds(60)) }
        try #require(managed.runtime.isPlayingVideo)

        store.backgroundVideoID = tab.id
        store.controlBackgroundVideo(.watch)
        store.videoPinned = true
        let dock = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 124))
        container.addSubview(dock)
        store.videoDock = dock
        store.refreshVideoPanel()
        host.displayWebView(nil)
        try await Task.sleep(for: .milliseconds(300))

        store.minimizeVideo()
        try await Task.sleep(for: .milliseconds(500))
        let pausedWhileMinimized = try await managed.evaluateJSInClientWorld("String(document.querySelector('video')?.paused)")
        #expect(pausedWhileMinimized == "false")
        #expect(managed.runtime.isPlayingVideo)
        #expect(!managed.runtime.isVideoPausedByVisibility)
    }

    @Test func videoWithoutAudioTrackDistinguishesVisibilityPauseFromUserPause() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp4 = dir.appendingPathComponent("video-only.mp4")
        try await makeSyntheticMP4(at: mp4, includeAudioTrack: false, durationSeconds: 4.0)
        let html = dir.appendingPathComponent("index.html")
        try """
        <body style="margin:0">
        <video style="width:320px;height:180px" autoplay loop src="video-only.mp4"></video>
        </body>
        """.write(to: html, atomically: true, encoding: .utf8)

        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        let tab = BrowserTab(title: "SilentVideo", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 640, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let host = OpaqueWebHostNSView()
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer {
            store.endBackgroundVideo()
            window.orderOut(nil)
        }
        host.displayWebView(managed.webView)
        managed.webView.loadFileURL(html, allowingReadAccessTo: dir)
        for _ in 0..<100 where managed.webView.isLoading { try await Task.sleep(for: .milliseconds(40)) }
        _ = try await managed.evaluateJSInClientWorld("""
            (() => { const v = document.querySelector('video'); if (v) { v.volume = 0.01; v.muted = false; v.play().catch(()=>{}); } return 'ok'; })()
            """)
        for _ in 0..<50 where !managed.runtime.isPlayingVideo { try await Task.sleep(for: .milliseconds(60)) }
        try #require(managed.runtime.isPlayingVideo)

        store.backgroundVideoID = tab.id
        store.controlBackgroundVideo(.watch)
        store.videoPinned = true
        let dock = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 124))
        container.addSubview(dock)
        store.videoDock = dock
        store.refreshVideoPanel()
        host.displayWebView(nil)
        try await Task.sleep(for: .milliseconds(350))
        try #require(managed.webView.isDescendant(of: dock))

        // 1. 再生中に最小化 → 非表示による WebKit 自動一時停止を許容（強制再生しない）し、再表示で自動復帰。
        store.minimizeVideo()
        try await Task.sleep(for: .milliseconds(500))
        let hiddenState = try await managed.evaluateJSInClientWorld("String(document.hidden)+','+String(document.querySelector('video')?.paused)")
        #expect(hiddenState?.hasPrefix("true,") == true)
        if hiddenState == "true,true" {
            #expect(managed.runtime.isVideoPausedByVisibility)
        }

        store.videoMinimized = false
        store.refreshVideoPanel()
        for _ in 0..<40 where !managed.runtime.isPlayingVideo { try await Task.sleep(for: .milliseconds(50)) }
        let resumedPaused = try await managed.evaluateJSInClientWorld("String(document.querySelector('video')?.paused)")
        #expect(resumedPaused == "false")
        #expect(managed.runtime.isPlayingVideo)
        #expect(!managed.runtime.isVideoPausedByVisibility)

        // 2. ユーザーが明示的に一時停止してから最小化 → 再表示しても停止を維持する。
        store.controlBackgroundVideo(.pause)
        for _ in 0..<30 where managed.runtime.isPlayingVideo || managed.runtime.isVideoPausedByVisibility { try await Task.sleep(for: .milliseconds(40)) }
        #expect(!managed.runtime.isPlayingVideo)
        #expect(!managed.runtime.isVideoPausedByVisibility)

        store.minimizeVideo()
        try await Task.sleep(for: .milliseconds(300))
        store.videoMinimized = false
        store.refreshVideoPanel()
        try await Task.sleep(for: .milliseconds(400))
        let stayedPaused = try await managed.evaluateJSInClientWorld("String(document.querySelector('video')?.paused)")
        #expect(stayedPaused == "true")
        #expect(!managed.runtime.isPlayingVideo)
        #expect(!managed.runtime.isVideoPausedByVisibility)
    }
}

// 実際のSpaceを切り替えるため、手元で動画ファイルを指定した場合だけ実行する。
@MainActor
@Test(.enabled(if: TestTiers.isVideoQAEnabled))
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
    let hasAudioTrack: Bool
    if remote != nil {
        hasAudioTrack = true
    } else {
        let asset = AVURLAsset(url: dir.appendingPathComponent("test.mp4"))
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        hasAudioTrack = !audioTracks.isEmpty
    }
    store.minimizeVideo()
    try await Task.sleep(for: .milliseconds(500))
    if hasAudioTrack {
        #expect(managed.runtime.isPlayingVideo)
    } else {
        let paused = try await managed.evaluateJSInClientWorld("String(document.querySelector('video')?.paused)")
        if paused == "true" {
            #expect(managed.runtime.isVideoPausedByVisibility)
        }
        store.videoMinimized = false
        store.refreshVideoPanel()
        for _ in 0..<40 where !managed.runtime.isPlayingVideo { try await Task.sleep(for: .milliseconds(50)) }
        #expect(managed.runtime.isPlayingVideo)
    }
    store.endBackgroundVideo()
    host.displayWebView(managed.webView)
    #expect(managed.webView.superview === host)
}
