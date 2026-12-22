import AppKit
import Foundation
import QuartzCore
import Testing
import WebKit
import ArchCore

@Suite("BackForwardSnapshot", .serialized)
struct BackForwardSnapshotTests {
    private func makeSolidImage(r: UInt8, g: UInt8, b: UInt8) -> CGImage {
        var bytes: [UInt8] = [r, g, b, 255]
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }

    @MainActor
    @Test("BackForwardSnapshotCache enforces LRU capacity and promotes recently accessed items")
    func cacheLRUEvictionAndPromotion() {
        let cache = BackForwardSnapshotCache(maxEntries: 3)
        let img1 = makeSolidImage(r: 255, g: 0, b: 0)
        let img2 = makeSolidImage(r: 0, g: 255, b: 0)
        let img3 = makeSolidImage(r: 0, g: 0, b: 255)
        let img4 = makeSolidImage(r: 255, g: 255, b: 0)

        cache.store(image: img1, forItemID: nil, urlString: "https://example.com/1")
        cache.store(image: img2, forItemID: nil, urlString: "https://example.com/2")
        cache.store(image: img3, forItemID: nil, urlString: "https://example.com/3")
        #expect(cache.count == 3)

        // Promote item 1 so item 2 becomes the least-recently-used entry
        #expect(cache.image(forItemID: nil, urlString: "https://example.com/1") != nil)

        cache.store(image: img4, forItemID: nil, urlString: "https://example.com/4")
        #expect(cache.count == 3)
        #expect(cache.image(forItemID: nil, urlString: "https://example.com/2") == nil)
        #expect(cache.image(forItemID: nil, urlString: "https://example.com/1") != nil)
        #expect(cache.image(forItemID: nil, urlString: "https://example.com/4") != nil)

        cache.clear()
        #expect(cache.count == 0)
    }

    @MainActor
    @Test("SwipeSnapshotLayerInjector fills empty back/forward snapshot layers without overwriting native contents")
    func layerInjectorRespectsDirectionAndNativeContents() {
        let backImg = makeSolidImage(r: 200, g: 30, b: 30)
        let fwdImg = makeSolidImage(r: 30, g: 60, b: 220)

        // 1. Back swipe: Gesture Swipe Root Layer sits BELOW live layer (index 0)
        let hostBack = CALayer()
        let swipeRootBack = CALayer()
        swipeRootBack.name = SwipeSnapshotLayerInjector.swipeRootLayerName
        let snapBack = CALayer()
        snapBack.name = SwipeSnapshotLayerInjector.swipeSnapshotLayerName
        swipeRootBack.addSublayer(snapBack)
        let liveBack = CALayer()
        liveBack.name = "drawing area root"
        hostBack.addSublayer(swipeRootBack)
        hostBack.addSublayer(liveBack)

        var requestedDir: SwipeNavigationDirection?
        let injectedBack = SwipeSnapshotLayerInjector.injectIfEmpty(in: hostBack) { dir in
            requestedDir = dir
            return dir == .back ? backImg : fwdImg
        }
        #expect(injectedBack == true && requestedDir == .back && snapBack.contents != nil)

        // Re-running must NOT overwrite existing contents
        let secondRun = SwipeSnapshotLayerInjector.injectIfEmpty(in: hostBack) { _ in fwdImg }
        #expect(secondRun == false)

        // 2. Forward swipe: Gesture Swipe Root Layer sits ABOVE live layer (index 1)
        let hostFwd = CALayer()
        let liveFwd = CALayer()
        liveFwd.name = "drawing area root"
        let swipeRootFwd = CALayer()
        swipeRootFwd.name = SwipeSnapshotLayerInjector.swipeRootLayerName
        let snapFwd = CALayer()
        snapFwd.name = SwipeSnapshotLayerInjector.swipeSnapshotLayerName
        swipeRootFwd.addSublayer(snapFwd)
        hostFwd.addSublayer(liveFwd)
        hostFwd.addSublayer(swipeRootFwd)

        var fwdDir: SwipeNavigationDirection?
        let injectedFwd = SwipeSnapshotLayerInjector.injectIfEmpty(in: hostFwd) { dir in
            fwdDir = dir
            return dir == .forward ? fwdImg : backImg
        }
        #expect(injectedFwd == true && fwdDir == .forward && snapFwd.contents != nil)
    }

    @MainActor
    @Test("ManagedWebTab captures a non-empty snapshot into snapshotCache after page load")
    func managedWebTabCapturesPageSnapshot() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-snap-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Snap Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 480, height: 320)

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        managed.webView.loadHTMLString(
            "<html><body style='background:#2266cc;margin:0;height:100vh'><h1>Preview</h1></body></html>",
            baseURL: URL(string: "https://example.com/snap")
        )
        let loadDeadline = Date().addingTimeInterval(2.5)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        managed.captureCurrentPageSnapshotIfReady()
        let snapDeadline = Date().addingTimeInterval(2.5)
        while managed.snapshotCache.count == 0 && Date() < snapDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(managed.snapshotCache.count >= 1)
    }
}
