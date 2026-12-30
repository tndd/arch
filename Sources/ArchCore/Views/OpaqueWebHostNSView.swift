import AppKit
@preconcurrency import WebKit

/// Opaque AppKit host layer for WKWebView.
/// Uses CoreAnimation's native `layer.cornerRadius` + `cornerCurve = .continuous` instead of
/// SwiftUI `.clipShape` + `.shadow`, avoiding per-frame CAShapeLayer offscreen render passes
/// and preserving WindowServer occlusion culling + Direct-to-Display video overlays.
public final class OpaqueWebHostNSView: NSView {
    /// Maximum number of recently visited `WKWebView`s kept attached (hidden) in the host
    /// hierarchy so switching back to heavy SPAs (e.g. Gemini) avoids full tile/layer rebuilds (#24).
    public static let maxRetainedHiddenWebViews = 6
    public var maxRetainedHiddenWebViewsLimit: Int = OpaqueWebHostNSView.maxRetainedHiddenWebViews
    private var recentWebViewOrder: [ObjectIdentifier] = []

    var displayRevision = 0
    var attachmentDeferred = false
    /// 全画面遷移中（`willEnter`/`willExit`〜`didEnter`/`didExit`）は `WKWebView` への
    /// `setFrameSize:` を抑止し、WebKit の `_doWindowSnapshotReadinessUpdate` による
    /// 休眠タブ例外（#116）やロード停滞ページの遷移永久停止（#147）を防ぐ。
    public private(set) var isFullScreenResizeFrozen = false

    public var hostCornerRadius: CGFloat = 8 {
        didSet {
            guard abs(oldValue - hostCornerRadius) > 0.01 else { return }
            applyLayerStyle()
        }
    }

    public override var isOpaque: Bool {
        true
    }

    public override var isFlipped: Bool {
        true
    }

    public init(cornerRadius: CGFloat = 8) {
        self.hostCornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        applyLayerStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerStyle()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncWebViewFramesToBounds()
    }

    public override func layout() {
        super.layout()
        syncWebViewFramesToBounds()
    }

    private func applyLayerStyle() {
        guard let layer else { return }
        layer.isOpaque = true
        layer.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer.cornerRadius = hostCornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = hostCornerRadius > 0 || isFullScreenResizeFrozen
    }

    /// `_suspendPage:` 実行直前に非表示タブをホストから確実に退避し、`recentWebViewOrder` も掃除する (#151)。
    /// `attachmentDeferred` 中（Display Hold や全画面遷移中）でも退避をスキップしない。
    @discardableResult
    internal func detachHiddenWebViewForSuspension(_ webView: WKWebView) -> Bool {
        guard webView.superview === self,
              webView.isHidden,
              webView.fullscreenState == .notInFullscreen else {
            return false
        }
        webView.removeFromSuperview()
        recentWebViewOrder.removeAll { $0 == ObjectIdentifier(webView) }
        return true
    }

    /// 全画面遷移開始時に非表示・休眠・背面ウォーミングの `WKWebView` をすべて退避し、
    /// 遷移リサイズ中のフレーム更新を抑止する（#116, #147）。
    /// 表示中の前面タブ（非休眠）だけは AppKit の遷移前スナップショットを保つため残し、
    /// 遷移完了後に `endFullScreenTransition()` で新しい bounds へ同期する。
    @discardableResult
    public func beginFullScreenTransition() -> Int {
        displayRevision &+= 1
        isFullScreenResizeFrozen = true
        applyLayerStyle()
        let frontVisible = subviews.last(where: { !$0.isHidden })
        var detachedCount = 0
        for subview in subviews {
            guard let webView = subview as? WKWebView else { continue }
            guard webView.fullscreenState == .notInFullscreen else { continue }
            let isSuspended = WebKitSPI.isSuspendedOrSuspending(webView)
            if subview !== frontVisible || subview.isHidden || isSuspended {
                webView.removeFromSuperview()
                detachedCount += 1
            }
        }
        if detachedCount > 0 {
            let liveIDs = Set(subviews.map { ObjectIdentifier($0) })
            recentWebViewOrder.removeAll { !liveIDs.contains($0) }
        }
        return detachedCount
    }

    /// 全画面遷移の終了（またはガード失効）後にフレーム追従を再開し、
    /// 残っている `WKWebView` を現在の bounds へ即座に同期する。
    public func endFullScreenTransition() {
        guard isFullScreenResizeFrozen else { return }
        isFullScreenResizeFrozen = false
        applyLayerStyle()
        syncWebViewFramesToBounds()
        needsLayout = true
    }

    private func syncWebViewFramesToBounds() {
        guard !isFullScreenResizeFrozen else { return }
        for subview in subviews {
            guard let webView = subview as? WKWebView else { continue }
            syncWebViewFrameIfNeeded(webView)
        }
    }

    private func syncWebViewFrameIfNeeded(_ webView: WKWebView) {
        guard !isFullScreenResizeFrozen, webView.superview === self else { return }
        guard webView.fullscreenState == .notInFullscreen else { return }
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            if webView.isHidden {
                detachHiddenWebViewForSuspension(webView)
                return
            }
            WebKitSPI.performOrDeferUntilResumed(webView, key: "opaqueHostSyncFrame") { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.syncWebViewFrameIfNeeded(webView)
            }
            return
        }
        let targetFrame = bounds
        if webView.frame != targetFrame {
            webView.frame = targetFrame
        }
    }

    private func prepareManualLayout(for webView: WKWebView) {
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
    }

    /// Shows `targetWebView` while keeping up to `maxRetainedHiddenWebViews` recently viewed
    /// WebViews attached with `isHidden = true` to avoid full CoreAnimation/tile rebuild stalls
    /// on rapid tab switches (#24).
    ///
    /// Any `warmingWebViews` (e.g. a newly selected tab loading behind Display Hold, or prewarming
    /// favorite tabs) are attached at full host bounds *below* `targetWebView` with `isHidden = false`
    /// so WebKit loads them in-window with real viewport dimensions instead of throttling or
    /// suspending them as off-window `0×0` pages.
    public func displayWebView(_ targetWebView: WKWebView?, warmingWebViews: [WKWebView] = []) {
        let warmingFiltered = warmingWebViews.filter { $0 !== targetWebView }
        let protectedIDs = Set(
            ([targetWebView].compactMap { $0 } + warmingFiltered).map { ObjectIdentifier($0) }
        )

        // Hide every non-target, non-warming subview immediately so idle background tabs
        // neither paint nor intercept clicks.
        for subview in subviews where !protectedIDs.contains(ObjectIdentifier(subview)) {
            subview.isHidden = true
        }

        // Attach warming WebViews behind the active target (or at the bottom when target is nil
        // and a SwiftUI backdrop covers the canvas) at full viewport bounds.
        for warming in warmingFiltered {
            prepareManualLayout(for: warming)
            if warming.superview !== self {
                warming.isHidden = false
                if let targetWebView, targetWebView.superview === self {
                    addSubview(warming, positioned: .below, relativeTo: targetWebView)
                } else {
                    addSubview(warming, positioned: .below, relativeTo: subviews.first)
                }
            } else {
                warming.isHidden = false
                if let targetWebView, targetWebView.superview === self {
                    addSubview(warming, positioned: .below, relativeTo: targetWebView)
                }
            }
            syncWebViewFrameIfNeeded(warming)
            let wID = ObjectIdentifier(warming)
            recentWebViewOrder.removeAll { $0 == wID }
            recentWebViewOrder.append(wID)
        }

        if let targetWebView {
            prepareManualLayout(for: targetWebView)
            if targetWebView.superview !== self {
                targetWebView.isHidden = false
                addSubview(targetWebView)
                syncWebViewFrameIfNeeded(targetWebView)
                Self.restoreWebViewFirstResponderIfAppropriate(for: targetWebView, in: window)
                if let archWV = targetWebView as? ArchWebView {
                    archWV.onBecameVisibleInWindow?()
                }
            } else {
                let wasHidden = targetWebView.isHidden
                let promotedToFront = (subviews.last !== targetWebView)
                targetWebView.isHidden = false
                // Keep active WebView on top of hidden and warming siblings in z-order.
                if promotedToFront {
                    addSubview(targetWebView, positioned: .above, relativeTo: nil)
                }
                syncWebViewFrameIfNeeded(targetWebView)
                if wasHidden || promotedToFront {
                    Self.restoreWebViewFirstResponderIfAppropriate(for: targetWebView, in: window)
                    if let archWV = targetWebView as? ArchWebView {
                        archWV.onBecameVisibleInWindow?()
                    }
                }
            }

            let targetID = ObjectIdentifier(targetWebView)
            recentWebViewOrder.removeAll { $0 == targetID }
            recentWebViewOrder.append(targetID)
        }

        // Prune dead references and evict oldest hidden WebViews past the retention cap.
        let liveIDs = Set(subviews.map { ObjectIdentifier($0) })
        recentWebViewOrder.removeAll { !liveIDs.contains($0) }

        let effectiveRetention = max(1, maxRetainedHiddenWebViewsLimit)
        let maxTotal = max(effectiveRetention + 1, protectedIDs.count)
        while recentWebViewOrder.count > maxTotal {
            guard let evictIdx = recentWebViewOrder.firstIndex(where: { !protectedIDs.contains($0) }) else {
                break
            }
            let oldestID = recentWebViewOrder.remove(at: evictIdx)
            if let victim = subviews.first(where: { ObjectIdentifier($0) == oldestID }) {
                victim.removeFromSuperview()
            }
        }
    }

    /// Restores AppKit `firstResponder` to `webView` when returning to a tab or after closing a
    /// menu/popover/sheet so WebKit redraws the blinking text caret in `<input>`/`contenteditable`
    /// fields (e.g. Muse chat composer, #91) without stealing focus from active native text inputs
    /// such as Command Bar, Find-in-Page, or inline rename fields.
    @discardableResult
    public static func restoreWebViewFirstResponderIfAppropriate(
        for webView: WKWebView,
        in window: NSWindow?
    ) -> Bool {
        guard let window, window.attachedSheet == nil, !webView.isHidden, webView.window === window else {
            return false
        }
        if let current = window.firstResponder {
            if current === webView {
                return false
            }
            if let currentView = current as? NSView {
                if currentView.isDescendant(of: webView) {
                    return false
                }
                // Never steal focus from a visible native text editor (Command Bar, Find Bar, Inline Rename).
                if (currentView is NSTextView || currentView is NSTextField) && !currentView.isHiddenOrHasHiddenAncestor {
                    return false
                }
            }
        }
        return window.makeFirstResponder(webView)
    }
}
