import AppKit
import Foundation
import ObjectiveC.runtime
import QuartzCore
@preconcurrency import WebKit

/// Bounded LRU snapshot cache for a single tab's back/forward history items (#16).
/// Uses `WKWebView.takeSnapshot(with:)` (which reads directly from WebKit's composited page
/// without requiring macOS Screen Recording TCC permission, unlike WebKit's internal
/// `CGSHWCaptureWindowList` path that renders black in non-Apple-signed apps on macOS 15+).
@MainActor
public final class BackForwardSnapshotCache {
    public struct Entry {
        public let itemID: ObjectIdentifier?
        public let urlString: String
        public let image: CGImage
        public let capturedAt: Date
    }

    public let maxEntries: Int
    private var entries: [Entry] = []

    public init(maxEntries: Int = 8) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int {
        entries.count
    }

    public func store(image: CGImage, forItemID itemID: ObjectIdentifier?, urlString: String) {
        guard !urlString.isEmpty || itemID != nil else { return }
        entries.removeAll { existing in
            if let itemID, let existingID = existing.itemID, existingID == itemID {
                return true
            }
            return !urlString.isEmpty && existing.urlString == urlString
        }
        entries.append(Entry(itemID: itemID, urlString: urlString, image: image, capturedAt: Date()))
        while entries.count > maxEntries {
            entries.removeFirst()
        }
    }

    public func image(forItemID itemID: ObjectIdentifier?, urlString: String) -> CGImage? {
        if let itemID, let idx = entries.lastIndex(where: { $0.itemID == itemID }) {
            let entry = entries.remove(at: idx)
            entries.append(entry)
            return entry.image
        }
        if !urlString.isEmpty, let idx = entries.lastIndex(where: { $0.urlString == urlString }) {
            let entry = entries.remove(at: idx)
            entries.append(entry)
            return entry.image
        }
        return nil
    }

    public func clear() {
        entries.removeAll()
    }
}

/// Direction resolved from WebKit's swipe gesture layer ordering.
public enum SwipeNavigationDirection: Equatable, Sendable {
    case back
    case forward
}

/// Inspects WebKit's native `ViewGestureControllerMac` swipe layer hierarchy and injects a
/// cached `CGImage` into `Gesture Swipe Snapshot Layer` whenever WebKit left its `contents`
/// empty (which otherwise displays solid black / `underPageBackgroundColor`).
@MainActor
public enum SwipeSnapshotLayerInjector {
    public static let swipeRootLayerName = "Gesture Swipe Root Layer"
    public static let swipeSnapshotLayerName = "Gesture Swipe Snapshot Layer"

    /// Finds `(rootLayer, snapshotLayer)` created by `ViewGestureControllerMac` inside `root`.
    public static func findSwipeLayers(in root: CALayer) -> (root: CALayer, snapshot: CALayer)? {
        var queue: [CALayer] = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            if current.name == swipeRootLayerName {
                if let snap = current.sublayers?.first(where: { $0.name == swipeSnapshotLayerName }) {
                    return (current, snap)
                }
            }
            if let sublayers = current.sublayers {
                queue.append(contentsOf: sublayers)
            }
        }
        return nil
    }

    /// Infers back vs forward swipe direction from the z-order of `Gesture Swipe Root Layer`
    /// relative to WebKit's live compositing layer (or falls back to `scrollingDeltaX`).
    /// In `ViewGestureControllerMac.mm`:
    /// - Back swipe (`swipingLeft == true`, finger left->right): inserts `m_swipeLayer` BELOW the live layer.
    /// - Forward swipe (`swipingLeft == false`, finger right->left): inserts `m_swipeLayer` ABOVE the live layer.
    public static func inferDirection(
        swipeRootLayer: CALayer,
        fallbackDeltaX: CGFloat = 0
    ) -> SwipeNavigationDirection {
        if let siblings = swipeRootLayer.superlayer?.sublayers,
           siblings.count >= 2,
           let idx = siblings.firstIndex(where: { $0 === swipeRootLayer }) {
            return idx == 0 ? .back : .forward
        }
        return fallbackDeltaX >= 0 ? .back : .forward
    }

    /// Injects `image` into the swipe snapshot layer ONLY if WebKit has not already populated
    /// `snapshotLayer.contents`. Returns `true` when an image was injected.
    @discardableResult
    public static func injectIfEmpty(
        in rootLayer: CALayer,
        fallbackDeltaX: CGFloat = 0,
        imageProvider: (SwipeNavigationDirection) -> CGImage?
    ) -> Bool {
        guard let (_, snapshotLayer) = findSwipeLayers(in: rootLayer),
              let swipeRoot = snapshotLayer.superlayer else {
            return false
        }
        if snapshotLayer.contents != nil {
            return false
        }
        let direction = inferDirection(swipeRootLayer: swipeRoot, fallbackDeltaX: fallbackDeltaX)
        guard let image = imageProvider(direction) else {
            return false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshotLayer.contents = image
        snapshotLayer.contentsGravity = .resizeAspectFill
        snapshotLayer.masksToBounds = true
        CATransaction.commit()
        return true
    }
}

/// `WKWebView` subclass that preserves 100% native WebKit back/forward swipe physics and
/// horizontal-scroll arbitration, while automatically filling in empty swipe snapshot layers
/// from `BackForwardSnapshotCache` during `.eventTracking` RunLoop frames (#16).
@MainActor
public final class ArchWebView: WKWebView {
    var onPowerTransition: ((String, String) -> Void)?
    /// 最初のページが描かれるまで見せる下地。WebKit の既定では、読み込み中ずっと白いままになる。
    /// 描画後は不透明に戻し、背後との合成を避ける。
    var loadingBackdrop: NSColor? {
        didSet {
            guard loadingBackdrop != oldValue else { return }
            setValue(loadingBackdrop == nil, forKey: "drawsBackground")
            needsDisplay = true
        }
    }

    public override func updateLayer() {
        super.updateLayer()
        if let loadingBackdrop { layer?.backgroundColor = loadingBackdrop.cgColor }
    }

    let videoFullscreenZoom = VideoFullscreenZoom()
    public var swipeSnapshotProvider: ((SwipeNavigationDirection) -> CGImage?)?
    var cachedSnapshot: ((WKBackForwardListItem) -> CGImage?)?
    var storeSnapshot: ((CGImage, WKBackForwardListItem) -> Void)?
    private(set) lazy var snapSwipe: SnapSwipeController = {
        let controller = SnapSwipeController()
        controller.webView = self
        return controller
    }()
    public var onBecameVisibleInWindow: (() -> Void)?
    public var onDidMoveToWindow: ((NSWindow?) -> Void)?
    nonisolated(unsafe) private var trackingTimer: Timer?
    private var trackingTicksRemaining: Int = 0
    private var lastHorizontalDeltaX: CGFloat = 0
    private var lastBackgroundOpenGestureAt: ContinuousClock.Instant?
    nonisolated(unsafe) private var pasteboardRestoreWorkItem: DispatchWorkItem?
    /// Keep staged `image.png` on the pasteboard long enough for WebKit's async IPC read even
    /// under heavy load, CI runners, or Low Power Mode (#6, #63, #65); guarded by `changeCount`.
    internal static let pasteboardRestoreDelay: TimeInterval = 3.0

    deinit {
        trackingTimer?.invalidate()
        pasteboardRestoreWorkItem?.cancel()
    }

    public func recordBackgroundOpenGesture(at now: ContinuousClock.Instant = .now) {
        lastBackgroundOpenGestureAt = now
        BackgroundOpenGestureTracker.shared.recordGesture(inWindow: window, at: now)
    }

    public func clearBackgroundOpenGesture() {
        lastBackgroundOpenGestureAt = nil
        BackgroundOpenGestureTracker.shared.clearGesture(inWindow: window)
    }

    public func hasRecentBackgroundOpenGesture(
        within duration: Duration = BackgroundOpenGestureTracker.defaultGestureWindow,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        if let timestamp = lastBackgroundOpenGestureAt {
            if now - timestamp <= duration {
                return true
            }
            lastBackgroundOpenGestureAt = nil
        }
        return BackgroundOpenGestureTracker.shared.hasRecentGesture(
            inWindow: window,
            within: duration,
            now: now
        )
    }

    public func consumeBackgroundOpenGesture() {
        lastBackgroundOpenGestureAt = nil
        BackgroundOpenGestureTracker.shared.consumeGesture(inWindow: window)
    }

    public override func mouseDown(with event: NSEvent) {
        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
            recordBackgroundOpenGesture()
        } else if BackgroundOpenGestureTracker.isPlainLeftMouseDown(event) {
            clearBackgroundOpenGesture()
        }
        super.mouseDown(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
            recordBackgroundOpenGesture()
        }
        super.mouseUp(with: event)
    }

    public override func otherMouseDown(with event: NSEvent) {
        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
            recordBackgroundOpenGesture()
        }
        super.otherMouseDown(with: event)
    }

    public override func otherMouseUp(with event: NSEvent) {
        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
            recordBackgroundOpenGesture()
        }
        super.otherMouseUp(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
            recordBackgroundOpenGesture()
        }
        super.keyDown(with: event)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        videoFullscreenZoom.moved(self)
        if window == nil { snapSwipe.finish() }
        snapSwipe.refresh()
        onDidMoveToWindow?(window)
        if window != nil && !isHidden {
            onBecameVisibleInWindow?()
        }
    }

    @objc public func paste(_ sender: Any?) {
        let restoreToken = ClipboardImagePasteStager.stageImageFileIfNeeded()
        defer {
            if let restoreToken {
                schedulePasteboardRestore(restoreToken)
            }
        }
        let sel = #selector(NSText.paste(_:))
        if let method = class_getInstanceMethod(WKWebView.self, sel) {
            typealias PasteIMP = @convention(c) (AnyObject, Selector, Any?) -> Void
            let imp = unsafeBitCast(method_getImplementation(method), to: PasteIMP.self)
            WebKitSPI.performSafely("ArchWebView.paste") {
                imp(self, sel, sender)
            }
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           let restoreToken = ClipboardImagePasteStager.stageImageFileIfNeeded() {
            defer { schedulePasteboardRestore(restoreToken) }
            return super.performKeyEquivalent(with: event)
        }
        return super.performKeyEquivalent(with: event)
    }

    private func schedulePasteboardRestore(_ token: ClipboardImagePasteStager.StagedPasteRestore) {
        pasteboardRestoreWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pasteboardRestoreWorkItem = nil
            ClipboardImagePasteStager.restoreIfUnchanged(token)
        }
        pasteboardRestoreWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pasteboardRestoreDelay, execute: item)
    }

    public override func scrollWheel(with event: NSEvent) {
        if snapSwipe.handle(event) { return }

        let isHorizontalGesture = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            && (event.phase == .began || event.phase == .changed)
            && allowsBackForwardNavigationGestures

        if isHorizontalGesture {
            lastHorizontalDeltaX = event.scrollingDeltaX
            beginSwipeSnapshotInjectionWatch()
        }

        super.scrollWheel(with: event)

        if isHorizontalGesture {
            attemptSwipeSnapshotInjection()
        } else if event.phase == .ended || event.phase == .cancelled {
            stopSwipeSnapshotInjectionWatch()
        }
    }

    private func beginSwipeSnapshotInjectionWatch() {
        trackingTicksRemaining = 30
        guard trackingTimer == nil else { return }
        let timer = Timer(
            timeInterval: 1.0 / 60.0,
            target: self,
            selector: #selector(handleSwipeInjectionTick(_:)),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
    }

    @objc private func handleSwipeInjectionTick(_ timer: Timer) {
        if attemptSwipeSnapshotInjection() || trackingTicksRemaining <= 0 {
            stopSwipeSnapshotInjectionWatch()
            return
        }
        trackingTicksRemaining -= 1
    }

    private func stopSwipeSnapshotInjectionWatch() {
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    @discardableResult
    private func attemptSwipeSnapshotInjection() -> Bool {
        guard let rootLayer = self.layer, let provider = swipeSnapshotProvider else {
            return false
        }
        return SwipeSnapshotLayerInjector.injectIfEmpty(
            in: rootLayer,
            fallbackDeltaX: lastHorizontalDeltaX,
            imageProvider: provider
        )
    }
}
