import AppKit
import Foundation
@preconcurrency import WebKit

extension ManagedWebTab {
    public func load(url: URL) {
        cancelPendingInitialLoad()
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        runtime.blockedCount = 0
        runtime.loadError = nil
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.load(URLRequest(url: url))
        }
    }

    public func reload(ignoringCache: Bool = false) {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        let retryURL = runtime.loadError != nil ? failedGET : nil
        let initialURL = webView.url == nil && pendingMainRequest == nil
            ? (runtime.loadError?.url ?? runtime.url ?? initialRequestURL) : nil
        runtime.loadError = nil
        WebKitSPI.ensureResumed(webView) { [weak self] in
            guard let self else { return }
            if let retryURL = retryURL ?? initialURL {
                var request = URLRequest(url: retryURL)
                if ignoringCache {
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                }
                self.webView.load(request)
            } else if ignoringCache {
                self.webView.reloadFromOrigin()
            } else {
                self.webView.reload()
            }
        }
    }

    public func stopLoading() {
        retryController.cancelForUserNavigation()
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        WebKitSPI.performSafely("stopLoading") {
            webView.stopLoading()
        }
    }

    public func goBack() {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.goBack()
        }
    }

    public func goForward() {
        retryController.cancelForUserNavigation()
        (webView as? ArchWebView)?.clearBackgroundOpenGesture()
        captureCurrentPageSnapshotIfReady()
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.goForward()
        }
    }

    public func cachedSwipeSnapshot(for direction: SwipeNavigationDirection) -> CGImage? {
        let item: WKBackForwardListItem? = (direction == .back)
            ? webView.backForwardList.backItem
            : webView.backForwardList.forwardItem
        guard let item else { return nil }
        return snapshotCache.image(forItemID: ObjectIdentifier(item), urlString: item.url.absoluteString)
    }

    /// Captures a lightweight snapshot of the currently rendered page into `snapshotCache`
    /// so back/forward trackpad swipe animations always show the real page content (#16).
    /// When `requireVisibleInFront` is true (used for automatic post-load captures), hidden
    /// or background-prewarming WebViews behind another visible tab skip GPU readback.
    public func captureCurrentPageSnapshotIfReady(requireVisibleInFront: Bool = false) {
        guard !WebKitSPI.isSuspendedOrSuspending(webView),
              !webView.isHidden,
              webView.bounds.width >= 32,
              webView.bounds.height >= 32 else {
            return
        }
        if requireVisibleInFront {
            guard webView.window != nil,
                  webView.superview?.subviews.last === webView else {
                return
            }
        }
        let currentItem = webView.backForwardList.currentItem
        let itemID = currentItem.map { ObjectIdentifier($0) }
        let urlString = currentItem?.url.absoluteString ?? webView.url?.absoluteString ?? ""
        guard !urlString.isEmpty else { return }

        let now = ContinuousClock.now
        if let last = lastSnapshotCapture,
           last.itemID == itemID,
           last.urlString == urlString,
           now - last.at < Self.snapshotDedupeWindow {
            return
        }
        lastSnapshotCapture = (itemID: itemID, urlString: urlString, at: now)

        let config = WKSnapshotConfiguration()
        let cappedWidth = min(webView.bounds.width, 1200)
        config.snapshotWidth = NSNumber(value: Double(cappedWidth))
        config.afterScreenUpdates = false

        WebKitSPI.performSafely("captureSwipeSnapshot") {
            webView.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, let image else { return }
                var rect = CGRect(origin: .zero, size: image.size)
                guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                    return
                }
                self.snapshotCache.store(image: cgImage, forItemID: itemID, urlString: urlString)
            }
        }
    }

    /// 「重く引いて滑る」戻るは戻り先を下に敷く。画像がなければ先に読み込んでおく。
    internal func preloadBackPageIfNeeded() {
        guard (webView as? ArchWebView)?.snapSwipe.isWanted() == true,
              webView.window != nil, !webView.isHidden, !webView.isLoading,
              !WebKitSPI.isSuspendedOrSuspending(webView),
              let item = webView.backForwardList.backItem,
              cachedSwipeSnapshot(for: .back) == nil else { return }
        backPagePreloader.preload(item, behind: webView) { [weak self, weak item] image in
            guard let item else { return }
            self?.snapshotCache.store(image: image, forItemID: ObjectIdentifier(item), urlString: item.url.absoluteString)
        }
    }

    internal func scheduleSettledSnapshotCapture() {
        // 低電力モードでは先回りの撮影を省く。ただし「重く引いて滑る」戻る / 進むは移動先の画像を下に敷くため、
        // 使う間は撮る。読み込みを伴わない移動では、ここが唯一の撮影の機会になる。
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled
            || (webView as? ArchWebView)?.snapSwipe.isWanted() == true else { return }
        snapshotCaptureTask?.cancel()
        snapshotCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.captureCurrentPageSnapshotIfReady(requireVisibleInFront: true)
            self.preloadBackPageIfNeeded()
        }
    }

    internal static var nonControlledVideoOverlayFixCSS: String {
        PageSupportScripts.nonControlledVideoOverlayFixCSS
    }

    internal static var nonControlledVideoOverlayFixJS: String {
        PageSupportScripts.nonControlledVideoOverlayFixJS
    }

    internal static func nonControlledVideoOverlayFixJS(lowPowerMode: Bool) -> String {
        PageSupportScripts.nonControlledVideoOverlayFixJS(lowPowerMode: lowPowerMode)
    }
}
