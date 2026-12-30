import AppKit
import SwiftUI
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
                webView.removeFromSuperview()
                recentWebViewOrder.removeAll { $0 == ObjectIdentifier(webView) }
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

public struct WebViewContainer: NSViewRepresentable, Equatable {
    public let managedTab: ManagedWebTab?
    public let tabID: UUID?
    public let warmingTabs: [ManagedWebTab]
    public var deferAttachment = false
    public let warmingTabIDs: [UUID]
    public let cornerRadius: CGFloat
    public let maxRetainedHiddenWebViews: Int

    public init(
        managedTab: ManagedWebTab?,
        deferAttachment: Bool = false,
        warmingTabs: [ManagedWebTab] = [],
        cornerRadius: CGFloat = 8,
        maxRetainedHiddenWebViews: Int = OpaqueWebHostNSView.maxRetainedHiddenWebViews
    ) {
        self.managedTab = managedTab
        self.tabID = managedTab?.tabID
        self.deferAttachment = deferAttachment
        self.warmingTabs = warmingTabs
        self.warmingTabIDs = warmingTabs.map(\.tabID)
        self.cornerRadius = cornerRadius
        self.maxRetainedHiddenWebViews = maxRetainedHiddenWebViews
    }

    public nonisolated static func == (lhs: WebViewContainer, rhs: WebViewContainer) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.deferAttachment == rhs.deferAttachment
            && lhs.warmingTabIDs == rhs.warmingTabIDs
            && abs(lhs.cornerRadius - rhs.cornerRadius) < 0.01
            && lhs.maxRetainedHiddenWebViews == rhs.maxRetainedHiddenWebViews
    }

    public func makeNSView(context: Context) -> OpaqueWebHostNSView {
        let host = OpaqueWebHostNSView(cornerRadius: cornerRadius)
        host.maxRetainedHiddenWebViewsLimit = maxRetainedHiddenWebViews
        return host
    }

    public func updateNSView(_ nsView: OpaqueWebHostNSView, context: Context) {
        if abs(nsView.hostCornerRadius - cornerRadius) > 0.01 {
            nsView.hostCornerRadius = cornerRadius
        }
        nsView.maxRetainedHiddenWebViewsLimit = maxRetainedHiddenWebViews
        // WebKitの再接続はSwiftUIのレイアウト処理後に行う。連続切替では最後の要求だけを採用する。
        nsView.attachmentDeferred = deferAttachment
        nsView.displayRevision &+= 1
        guard !deferAttachment, !nsView.isFullScreenResizeFrozen else { return }
        let revision = nsView.displayRevision
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView,
                  nsView.displayRevision == revision,
                  !nsView.attachmentDeferred,
                  !nsView.isFullScreenResizeFrozen else { return }
            nsView.displayWebView(managedTab?.webView, warmingWebViews: warmingTabs.map(\.webView))
        }
    }
}

/// Configures the hosting NSWindow once per window for an Arc-like ultra-thin frameless chrome
/// with an opaque backing store AND installs a local NSEvent monitor for hardware mouse
/// Back (button 3) / Forward (button 4) side buttons without touching middle-click (button 2).
public struct WindowChromeConfigurator: NSViewRepresentable {
    public var isWindowTranslucent: Bool
    public var sidebarWidth: CGFloat
    public var isCompactSidebarMode: Bool
    public var isSidebarPeekVisible: Bool
    public var isSidebarAutoHideSuspended: Bool
    public var shouldHideStandardWindowButtons: Bool
    public var onNavigateBack: (() -> Void)?
    public var onNavigateForward: (() -> Void)?
    public var onWindowOcclusionChanged: ((Bool) -> Void)?
    public var onFullScreenTransitionChanged: ((Bool) -> Void)?
    public var onFullScreenChanged: ((Bool) -> Void)?
    public var onSidebarPeekChanged: ((Bool) -> Void)?
    public var onDiagnostic: ((String, String) -> Void)?

    public init(
        isWindowTranslucent: Bool = false,
        sidebarWidth: CGFloat = 224,
        isCompactSidebarMode: Bool = false,
        isSidebarPeekVisible: Bool = false,
        isSidebarAutoHideSuspended: Bool = false,
        shouldHideStandardWindowButtons: Bool = false,
        onNavigateBack: (() -> Void)? = nil,
        onNavigateForward: (() -> Void)? = nil,
        onWindowOcclusionChanged: ((Bool) -> Void)? = nil,
        onFullScreenTransitionChanged: ((Bool) -> Void)? = nil,
        onFullScreenChanged: ((Bool) -> Void)? = nil,
        onSidebarPeekChanged: ((Bool) -> Void)? = nil,
        onDiagnostic: ((String, String) -> Void)? = nil
    ) {
        self.isWindowTranslucent = isWindowTranslucent
        self.sidebarWidth = sidebarWidth
        self.isCompactSidebarMode = isCompactSidebarMode
        self.isSidebarPeekVisible = isSidebarPeekVisible
        self.isSidebarAutoHideSuspended = isSidebarAutoHideSuspended
        self.shouldHideStandardWindowButtons = shouldHideStandardWindowButtons
        self.onNavigateBack = onNavigateBack
        self.onNavigateForward = onNavigateForward
        self.onWindowOcclusionChanged = onWindowOcclusionChanged
        self.onFullScreenTransitionChanged = onFullScreenTransitionChanged
        self.onFullScreenChanged = onFullScreenChanged
        self.onSidebarPeekChanged = onSidebarPeekChanged
        self.onDiagnostic = onDiagnostic
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            sidebarWidth: sidebarWidth,
            isCompactSidebarMode: isCompactSidebarMode,
            isSidebarPeekVisible: isSidebarPeekVisible,
            isSidebarAutoHideSuspended: isSidebarAutoHideSuspended,
            shouldHideStandardWindowButtons: shouldHideStandardWindowButtons,
            onNavigateBack: onNavigateBack,
            onNavigateForward: onNavigateForward,
            onWindowOcclusionChanged: onWindowOcclusionChanged,
            onFullScreenTransitionChanged: onFullScreenTransitionChanged,
            onFullScreenChanged: onFullScreenChanged,
            onSidebarPeekChanged: onSidebarPeekChanged,
            onDiagnostic: onDiagnostic
        )
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let coordinator = context.coordinator
        let translucent = isWindowTranslucent
        let hideButtons = shouldHideStandardWindowButtons
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            coordinator.configureIfNeeded(
                window: window,
                isWindowTranslucent: translucent,
                shouldHideStandardWindowButtons: hideButtons
            )
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.sidebarWidth = sidebarWidth
        coordinator.isCompactSidebarMode = isCompactSidebarMode
        coordinator.isSidebarPeekVisible = isSidebarPeekVisible
        coordinator.isSidebarAutoHideSuspended = isSidebarAutoHideSuspended
        coordinator.shouldHideStandardWindowButtons = shouldHideStandardWindowButtons
        coordinator.onNavigateBack = onNavigateBack
        coordinator.onNavigateForward = onNavigateForward
        coordinator.onWindowOcclusionChanged = onWindowOcclusionChanged
        coordinator.onFullScreenTransitionChanged = onFullScreenTransitionChanged
        coordinator.onFullScreenChanged = onFullScreenChanged
        coordinator.onSidebarPeekChanged = onSidebarPeekChanged
        coordinator.onDiagnostic = onDiagnostic
        let translucent = isWindowTranslucent
        let hideButtons = shouldHideStandardWindowButtons
        coordinator.desiredWindowTranslucent = translucent
        // Avoid redundant main-queue window mutations on every SwiftUI update and NEVER
        // mutate NSWindow opacity/background mid-fullscreen-transition on macOS 15 (#97).
        guard !coordinator.isInFullScreenTransition,
              !coordinator.isChromeSynced(
                  for: nsView.window,
                  isWindowTranslucent: translucent,
                  shouldHideStandardWindowButtons: hideButtons
              ) else {
            return
        }
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            coordinator.configureIfNeeded(
                window: window,
                isWindowTranslucent: translucent,
                shouldHideStandardWindowButtons: hideButtons
            )
        }
    }

    @MainActor
    public final class Coordinator {
        private weak var configuredWindow: NSWindow?
        var sidebarWidth: CGFloat
        var isCompactSidebarMode: Bool
        var isSidebarPeekVisible: Bool
        var isSidebarAutoHideSuspended: Bool
        var shouldHideStandardWindowButtons: Bool
        var desiredWindowTranslucent: Bool = false
        private var lastAppliedWindowTranslucent: Bool?
        private var lastAppliedHideButtons: Bool?
        var onNavigateBack: (() -> Void)?
        var onNavigateForward: (() -> Void)?
        var onWindowOcclusionChanged: ((Bool) -> Void)?
        var onFullScreenTransitionChanged: ((Bool) -> Void)?
        var onFullScreenChanged: ((Bool) -> Void)?
        var onSidebarPeekChanged: ((Bool) -> Void)?
        var onDiagnostic: ((String, String) -> Void)?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var sidebarEdgeHoverMonitor: Any?
        nonisolated(unsafe) private var interactionRecoveryObservers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var windowVisibilityObservers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var fullScreenObservers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var workspaceSpaceObserver: NSObjectProtocol?
        nonisolated(unsafe) private var occlusionDebounceTask: Task<Void, Never>?
        nonisolated(unsafe) private var spaceSettleCheckTask: Task<Void, Never>?
        nonisolated(unsafe) private var fullScreenTransitionGuardTask: Task<Void, Never>?
        /// True while AppKit is animating native fullscreen entry or exit so occlusion
        /// changes and window-chrome mutations mid-transition never freeze/suspend the window (#97).
        internal private(set) var isInFullScreenTransition = false
        /// Tracks the last reported fullscreen state so we only notify SwiftUI on transitions.
        private var transitionRevision = 0
        private var lastReportedFullScreen = false
        /// Debounce window occlusion->hidden transitions so fullscreen Space switch animations
        /// never freeze/suspend the active tab mid-transition (#62).
        private static let occlusionHideDebounce: Duration = .milliseconds(250)

        init(
            sidebarWidth: CGFloat = 224,
            isCompactSidebarMode: Bool = false,
            isSidebarPeekVisible: Bool = false,
            isSidebarAutoHideSuspended: Bool = false,
            shouldHideStandardWindowButtons: Bool = false,
            onNavigateBack: (() -> Void)?,
            onNavigateForward: (() -> Void)?,
            onWindowOcclusionChanged: ((Bool) -> Void)?,
            onFullScreenTransitionChanged: ((Bool) -> Void)? = nil,
            onFullScreenChanged: ((Bool) -> Void)? = nil,
            onSidebarPeekChanged: ((Bool) -> Void)? = nil,
            onDiagnostic: ((String, String) -> Void)? = nil
        ) {
            self.sidebarWidth = sidebarWidth
            self.isCompactSidebarMode = isCompactSidebarMode
            self.isSidebarPeekVisible = isSidebarPeekVisible
            self.isSidebarAutoHideSuspended = isSidebarAutoHideSuspended
            self.shouldHideStandardWindowButtons = shouldHideStandardWindowButtons
            self.onNavigateBack = onNavigateBack
            self.onNavigateForward = onNavigateForward
            self.onWindowOcclusionChanged = onWindowOcclusionChanged
            self.onFullScreenTransitionChanged = onFullScreenTransitionChanged
            self.onFullScreenChanged = onFullScreenChanged
            self.onSidebarPeekChanged = onSidebarPeekChanged
            self.onDiagnostic = onDiagnostic
        }

        internal func isChromeSynced(
            for window: NSWindow?,
            isWindowTranslucent: Bool,
            shouldHideStandardWindowButtons: Bool
        ) -> Bool {
            guard let window, configuredWindow === window else { return false }
            return lastAppliedWindowTranslucent == isWindowTranslucent
                && lastAppliedHideButtons == shouldHideStandardWindowButtons
        }

        deinit {
            occlusionDebounceTask?.cancel()
            spaceSettleCheckTask?.cancel()
            fullScreenTransitionGuardTask?.cancel()
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
            }
            if let sidebarEdgeHoverMonitor {
                NSEvent.removeMonitor(sidebarEdgeHoverMonitor)
            }
            for observer in interactionRecoveryObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            for observer in windowVisibilityObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            for observer in fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            if let workspaceSpaceObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(workspaceSpaceObserver)
            }
        }

        private func installWindowVisibilityObservers(for window: NSWindow) {
            for observer in windowVisibilityObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            windowVisibilityObservers.removeAll()
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification
            ]
            for name in names {
                let token = NotificationCenter.default.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.notifyWindowVisibility()
                    }
                }
                windowVisibilityObservers.append(token)
            }

            for observer in fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            fullScreenObservers.removeAll()

            let beginEnterToken = NotificationCenter.default.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
                }
            }
            fullScreenObservers.append(beginEnterToken)

            let beginExitToken = NotificationCenter.default.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleFullScreenTransitionWillBegin(enteringFullScreen: false)
                }
            }
            fullScreenObservers.append(beginExitToken)

            let endFullScreenNames: [Notification.Name] = [
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification
            ]
            for name in endFullScreenNames {
                let token = NotificationCenter.default.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let revision = self.transitionRevision
                        Task { @MainActor [weak self] in
                            guard let self, revision == self.transitionRevision else { return }
                            self.handleFullScreenTransitionDidEnd()
                        }
                    }
                }
                fullScreenObservers.append(token)
            }

            if workspaceSpaceObserver == nil {
                workspaceSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.activeSpaceDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleActiveSpaceChanged()
                    }
                }
            }
        }

        private func handleActiveSpaceChanged() {
            let win = configuredWindow
            let vis = win?.occlusionState.contains(.visible) ?? false
            let isFS = win?.styleMask.contains(.fullScreen) ?? false
            onDiagnostic?("activeSpaceChanged", "visible=\(vis) isFS=\(isFS) appActive=\(NSApp.isActive)")
            restoreWindowInteractivityIfNeeded()
            notifyWindowVisibility()
            scheduleMultiStepVisibilitySettleCheck(delaysMs: [250, 650, 1200])
        }

        /// Re-checks window visibility and interactivity across macOS's fullscreen Space slide
        /// animation window (~500–900ms), stopping as soon as a browser window reports visible (#62, #97).
        private func scheduleMultiStepVisibilitySettleCheck(delaysMs: [Int]) {
            spaceSettleCheckTask?.cancel()
            spaceSettleCheckTask = Task { @MainActor [weak self] in
                var elapsed = 0
                for targetMs in delaysMs {
                    let delta = max(0, targetMs - elapsed)
                    elapsed = targetMs
                    try? await Task.sleep(for: .milliseconds(delta))
                    guard !Task.isCancelled, let self else { return }
                    self.restoreWindowInteractivityIfNeeded()
                    self.notifyWindowVisibility()
                    if BrowserStore.hasLiveVisibleBrowserWindow(in: NSApp.windows) {
                        return
                    }
                }
            }
        }

        private static func setBehindWindowVibrancySuspended(_ suspended: Bool, in root: NSView?) {
            guard let root else { return }
            if let vev = root as? NSVisualEffectView, vev.blendingMode == .behindWindow {
                let targetState: NSVisualEffectView.State = suspended ? .inactive : (vev.isHidden ? .inactive : .followsWindowActiveState)
                if vev.state != targetState {
                    vev.state = targetState
                }
            }
            for sub in root.subviews {
                setBehindWindowVibrancySuspended(suspended, in: sub)
            }
        }

        @discardableResult
        private static func setFullScreenResizeFrozen(_ frozen: Bool, in root: NSView?) -> Int {
            guard let root else { return 0 }
            var detached = 0
            if let host = root as? OpaqueWebHostNSView {
                if frozen {
                    detached += host.beginFullScreenTransition()
                } else {
                    host.endFullScreenTransition()
                }
            }
            for sub in root.subviews {
                detached += setFullScreenResizeFrozen(frozen, in: sub)
            }
            return detached
        }

        internal func handleFullScreenTransitionWillBegin(enteringFullScreen: Bool = false) {
            transitionRevision &+= 1
            isInFullScreenTransition = true
            let detachedWebViews = Self.setFullScreenResizeFrozen(true, in: configuredWindow?.contentView)
            onFullScreenTransitionChanged?(true)
            let isOpaque = configuredWindow?.isOpaque ?? true
            let styleFS = configuredWindow?.styleMask.contains(.fullScreen) ?? false
            onDiagnostic?(
                enteringFullScreen ? "fullScreenWillEnter" : "fullScreenWillExit",
                "isOpaque=\(isOpaque) styleFS=\(styleFS) detached=\(detachedWebViews)"
            )
            occlusionDebounceTask?.cancel()
            occlusionDebounceTask = nil
            // Pause behind-window NSVisualEffectView compositing without tearing down views or
            // mutating NSWindow.isOpaque / SwiftUI state mid-fullscreen-transition on macOS 15 (#97).
            Self.setBehindWindowVibrancySuspended(true, in: configuredWindow?.contentView)
            if enteringFullScreen {
                configuredWindow?.acceptsMouseMovedEvents = true
                // Keep native traffic lights unhidden so macOS displays them in the fullscreen
                // titlebar overlay when the cursor moves to the top edge of the screen.
                updateStandardWindowButtonsVisibility(hidden: false)
            } else {
                updateStandardWindowButtonsVisibility(hidden: shouldHideStandardWindowButtons)
            }
            // Safety cap in case AppKit aborts fullscreen without firing a didEnter/didExit notification.
            fullScreenTransitionGuardTask?.cancel()
            fullScreenTransitionGuardTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled, let self, self.isInFullScreenTransition else { return }
                self.recoverMissingFullScreenNotification()
            }
        }

        internal func recoverMissingFullScreenNotification() {
            guard isInFullScreenTransition else { return }
            fullScreenTransitionGuardTask?.cancel()
            fullScreenTransitionGuardTask = nil
            isInFullScreenTransition = false
            Self.setFullScreenResizeFrozen(false, in: configuredWindow?.contentView)
            onFullScreenTransitionChanged?(false)
            guard let window = configuredWindow else {
                onDiagnostic?("fullScreenGuardExpired", "notificationMissing")
                return
            }
            // 中断した遷移ではボタンと背面効果が操作不能のまま残り得る。
            // styleMask だけで成功とは判定せず、遅れて届く完了通知も受け付ける。
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            let disabled = buttons.filter { !$0.isEnabled }
            onDiagnostic?("fullScreenGuardExpired",
                "styleFS=\(window.styleMask.contains(.fullScreen)) visible=\(window.isVisible) ignoresMouse=\(window.ignoresMouseEvents) disabled=\(disabled.count) sheet=\(window.attachedSheet != nil)")
            if window.attachedSheet == nil {
                window.ignoresMouseEvents = false
                for button in disabled { button.isEnabled = true }
                updateStandardWindowButtonsVisibility(hidden: !lastReportedFullScreen && shouldHideStandardWindowButtons)
            }
            Self.setBehindWindowVibrancySuspended(lastReportedFullScreen || !desiredWindowTranslucent, in: window.contentView)
            restoreWindowInteractivityIfNeeded()
            notifyWindowVisibility()
            scheduleMultiStepVisibilitySettleCheck(delaysMs: [200, 600, 1200])
        }

        internal func handleFullScreenTransitionDidEnd() {
            fullScreenTransitionGuardTask?.cancel()
            fullScreenTransitionGuardTask = nil
            isInFullScreenTransition = false
            Self.setFullScreenResizeFrozen(false, in: configuredWindow?.contentView)
            onFullScreenTransitionChanged?(false)
            let isFS = configuredWindow?.styleMask.contains(.fullScreen) ?? false
            onDiagnostic?(
                isFS ? "fullScreenDidEnter" : "fullScreenDidExit",
                "isOpaque=\(configuredWindow?.isOpaque ?? true) visible=\(configuredWindow?.occlusionState.contains(.visible) ?? false)"
            )
            updateReportedFullScreen(isFS)
            if isFS {
                configuredWindow?.acceptsMouseMovedEvents = true
                if isSidebarPeekVisible {
                    isSidebarPeekVisible = false
                    onSidebarPeekChanged?(false)
                }
                // Keep native traffic lights unhidden so macOS displays them in the fullscreen
                // titlebar overlay when the cursor moves to the top edge of the screen.
                updateStandardWindowButtonsVisibility(hidden: false)
            } else {
                if isSidebarPeekVisible {
                    isSidebarPeekVisible = false
                    onSidebarPeekChanged?(false)
                }
                updateStandardWindowButtonsVisibility(hidden: shouldHideStandardWindowButtons)
            }
            if let window = configuredWindow {
                let targetTranslucent = !isFS && desiredWindowTranslucent
                applyWindowOpacityAndBackground(window: window, isWindowTranslucent: targetTranslucent)
                lastAppliedWindowTranslucent = targetTranslucent
                lastAppliedHideButtons = isFS ? false : shouldHideStandardWindowButtons
                Self.setBehindWindowVibrancySuspended(isFS || !targetTranslucent, in: window.contentView)
            }
            restoreWindowInteractivityIfNeeded()
            notifyWindowVisibility()
            scheduleMultiStepVisibilitySettleCheck(delaysMs: [200, 600, 1200])
        }

        private func applyWindowOpacityAndBackground(window: NSWindow, isWindowTranslucent: Bool) {
            let desiredOpaque = !isWindowTranslucent
            let desiredBackgroundColor: NSColor = isWindowTranslucent ? .clear : .windowBackgroundColor
            if window.isOpaque != desiredOpaque {
                window.isOpaque = desiredOpaque
            }
            if window.backgroundColor != desiredBackgroundColor {
                window.backgroundColor = desiredBackgroundColor
            }
        }

        private func updateStandardWindowButtonsVisibility(hidden: Bool, window overrideWindow: NSWindow? = nil) {
            guard let window = overrideWindow ?? configuredWindow else { return }
            let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for type in types {
                if let button = window.standardWindowButton(type), button.isHidden != hidden {
                    button.isHidden = hidden
                }
            }
        }

        private func hasActivePopupWindow(excluding mainWindow: NSWindow) -> Bool {
            NSApp.windows.contains { candidate in
                guard candidate !== mainWindow, candidate.isVisible else { return false }
                if candidate.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                    return true
                }
                let name = candidate.className
                return name.contains("Popover") || name.contains("Menu")
            }
        }

        private func updateReportedFullScreen(_ isFS: Bool) {
            guard lastReportedFullScreen != isFS else { return }
            lastReportedFullScreen = isFS
            onFullScreenChanged?(isFS)
        }

        private func installSidebarEdgeHoverMonitorIfNeeded() {
            guard sidebarEdgeHoverMonitor == nil else { return }
            sidebarEdgeHoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
                guard let self,
                      let window = self.configuredWindow,
                      self.isCompactSidebarMode,
                      event.window === window else {
                    return event
                }
                let loc = event.locationInWindow
                guard loc.y >= 0 && loc.y <= window.frame.height else { return event }
                let isFS = window.styleMask.contains(.fullScreen)

                if event.type == .leftMouseDown {
                    if self.isSidebarPeekVisible,
                       loc.x > self.sidebarWidth + 12,
                       !self.isSidebarAutoHideSuspended,
                       window.attachedSheet == nil {
                        self.isSidebarPeekVisible = false
                        if !isFS {
                            self.updateStandardWindowButtonsVisibility(hidden: true, window: window)
                        }
                        Task { @MainActor [weak self] in
                            self?.onSidebarPeekChanged?(false)
                        }
                    }
                    return event
                }

                // .mouseMoved: do not toggle while dragging
                guard NSEvent.pressedMouseButtons == 0 else { return event }

                if !self.isSidebarPeekVisible {
                    if loc.x >= 0 && loc.x <= 10 {
                        self.isSidebarPeekVisible = true
                        if !isFS {
                            self.updateStandardWindowButtonsVisibility(hidden: false, window: window)
                        }
                        Task { @MainActor [weak self] in
                            self?.onSidebarPeekChanged?(true)
                        }
                    }
                } else {
                    if loc.x > self.sidebarWidth + 24,
                       !self.isSidebarAutoHideSuspended,
                       window.attachedSheet == nil,
                       !self.hasActivePopupWindow(excluding: window) {
                        self.isSidebarPeekVisible = false
                        if !isFS {
                            self.updateStandardWindowButtonsVisibility(hidden: true, window: window)
                        }
                        Task { @MainActor [weak self] in
                            self?.onSidebarPeekChanged?(false)
                        }
                    }
                }
                return event
            }
        }

        private func notifyWindowVisibility() {
            if isInFullScreenTransition {
                occlusionDebounceTask?.cancel()
                occlusionDebounceTask = nil
                return
            }

            guard let application = NSApp else { return }
            let anyBrowserWindowVisible = BrowserStore.hasLiveVisibleBrowserWindow(in: application.windows)
            if anyBrowserWindowVisible {
                occlusionDebounceTask?.cancel()
                occlusionDebounceTask = nil
                onWindowOcclusionChanged?(true)
                return
            }

            occlusionDebounceTask?.cancel()
            occlusionDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.occlusionHideDebounce)
                guard !Task.isCancelled, let self, !self.isInFullScreenTransition else { return }
                self.occlusionDebounceTask = nil
                let stillHidden = !BrowserStore.hasLiveVisibleBrowserWindow(in: NSApp.windows)
                if stillHidden {
                    self.onWindowOcclusionChanged?(false)
                }
            }
        }

        private func installInteractionRecoveryObserversIfNeeded() {
            guard interactionRecoveryObservers.isEmpty else { return }
            let names: [Notification.Name] = [
                NSMenu.didEndTrackingNotification,
                NSPopover.didCloseNotification,
                NSWindow.didEndSheetNotification
            ]
            for name in names {
                let token = NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.restoreWindowInteractivityIfNeeded()
                    }
                }
                interactionRecoveryObservers.append(token)
            }
        }

        /// Guard against macOS menu/popover/sheet dismissal leaving the browser window
        /// ignoring mouse events or stranded without key focus.
        private func restoreWindowInteractivityIfNeeded() {
            guard !isInFullScreenTransition, let window = configuredWindow, window.isVisible else { return }
            if window.ignoresMouseEvents {
                window.ignoresMouseEvents = false
            }
            if NSApp.isActive,
               NSApp.keyWindow == nil,
               window.attachedSheet == nil,
               !window.isMiniaturized {
                window.makeKey()
            }
            // After menus/popovers/sheets or Space switches, if firstResponder fell back to the
            // bare NSWindow or a hidden WKWebView, restore it to the visible frontmost WKWebView (#91).
            if let frontWebView = Self.findVisibleFrontmostWebView(in: window.contentView) {
                OpaqueWebHostNSView.restoreWebViewFirstResponderIfAppropriate(for: frontWebView, in: window)
                WebKitSPI.ensureAnimationsPlaying(for: frontWebView)
            }
        }

        private static func findVisibleFrontmostWebView(in root: NSView?) -> WKWebView? {
            guard let root, !root.isHidden else { return nil }
            if let host = root as? OpaqueWebHostNSView {
                return host.subviews.reversed().compactMap { $0 as? WKWebView }.first(where: { !$0.isHidden })
            }
            for sub in root.subviews.reversed() {
                if let found = findVisibleFrontmostWebView(in: sub) {
                    return found
                }
            }
            return nil
        }

        private static func isInsideWebView(_ view: NSView?) -> Bool {
            var current = view
            while let candidate = current {
                if candidate is WKWebView {
                    return true
                }
                current = candidate.superview
            }
            return false
        }

        func configureIfNeeded(
            window: NSWindow,
            isWindowTranslucent: Bool = false,
            shouldHideStandardWindowButtons: Bool = false
        ) {
            desiredWindowTranslucent = isWindowTranslucent
            // Never mutate window opacity/background/chrome while AppKit is animating fullscreen (#97).
            if configuredWindow === window && isInFullScreenTransition {
                return
            }
            let isFS = window.styleMask.contains(.fullScreen)
            let effectiveTranslucent = !isFS && isWindowTranslucent
            applyWindowOpacityAndBackground(window: window, isWindowTranslucent: effectiveTranslucent)
            lastAppliedWindowTranslucent = isWindowTranslucent
            lastAppliedHideButtons = isFS ? false : shouldHideStandardWindowButtons
            if !window.acceptsMouseMovedEvents {
                window.acceptsMouseMovedEvents = true
            }
            updateStandardWindowButtonsVisibility(hidden: isFS ? false : shouldHideStandardWindowButtons, window: window)
            installInteractionRecoveryObserversIfNeeded()
            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp]
                ) { [weak self] event in
                    guard let self, let targetWindow = self.configuredWindow else { return event }
                    guard event.window === targetWindow || NSApp.keyWindow === targetWindow else { return event }
                    // WebView 内の Cmd+クリック / 中クリックを AppKit 層で記録し、JS window.open 経由でも
                    // バックグラウンドタブ起動意図を取りこぼさないようにする（サイドバーの Cmd+選択は対象外）。
                    if let contentView = targetWindow.contentView,
                       Self.isInsideWebView(contentView.hitTest(event.locationInWindow)) {
                        if BackgroundOpenGestureTracker.isBackgroundOpenEvent(event) {
                            BackgroundOpenGestureTracker.shared.recordGesture(inWindow: targetWindow)
                        } else if BackgroundOpenGestureTracker.isPlainLeftMouseDown(event) {
                            BackgroundOpenGestureTracker.shared.clearGesture(inWindow: targetWindow)
                        }
                    }
                    // Button 2 = middle click (preserve for open-in-new-tab).
                    // Button 3 = mouse Back side button, Button 4 = mouse Forward side button.
                    if (event.type == .otherMouseDown || event.type == .otherMouseUp),
                       (event.buttonNumber == 3 || event.buttonNumber == 4) {
                        if event.type == .otherMouseUp {
                            let isBack = (event.buttonNumber == 3)
                            Task { @MainActor [weak self] in
                                if isBack {
                                    self?.onNavigateBack?()
                                } else {
                                    self?.onNavigateForward?()
                                }
                            }
                        }
                        return nil
                    }
                    return event
                }
            }

            guard configuredWindow !== window else { return }
            configuredWindow = window
            installWindowVisibilityObservers(for: window)
            installSidebarEdgeHoverMonitorIfNeeded()
            let initialFullScreen = window.styleMask.contains(.fullScreen)
            updateStandardWindowButtonsVisibility(hidden: initialFullScreen ? false : shouldHideStandardWindowButtons, window: window)
            updateReportedFullScreen(initialFullScreen)

            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.collectionBehavior.remove(.fullScreenAuxiliary)
            // Opacity/background are synced at the top of configureIfNeeded based on
            // whether behind-window sidebar vibrancy is enabled.
            applyWindowOpacityAndBackground(window: window, isWindowTranslucent: effectiveTranslucent)
            // Must be false so sidebar items (Favorites, tabs, folders) start drag-and-drop cleanly
            // instead of moving the entire window.
            window.isMovableByWindowBackground = false
            // Never set `window.toolbar = nil` on a SwiftUI `.windowStyle(.hiddenTitleBar)` window:
            // on macOS 15 Sequoia, tearing out SwiftUI's managed toolbar breaks native fullscreen
            // transition (`NSToolbarFullScreenWindow`) and can freeze the app when clicking the green button.
            window.titlebarSeparatorStyle = .none
        }
    }
}

/// Dedicated native AppKit drag strip for moving the frameless window from safe chrome areas
/// (such as the sidebar top header bar or outer window bezel) without interfering with item drag-and-drop.
public struct WindowDragRegionView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    public func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

public final class WindowDragNSView: NSView {
    public override var mouseDownCanMoveWindow: Bool {
        !(window?.styleMask.contains(.fullScreen) ?? false)
    }

    public override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        if event.clickCount == 2 {
            window.performZoom(nil)
            return
        }

        // Wait for actual drag movement (>= 2pt) before entering AppKit's window-drag loop
        // so plain single clicks in header/footer chrome exit cleanly on mouseUp.
        // Never block `until: .distantFuture` because menu/popover dismissal can swallow a mouseUp.
        guard (NSEvent.pressedMouseButtons & 1) != 0 else { return }
        let origin = event.locationInWindow
        let deadline = Date(timeIntervalSinceNow: 0.75)
        while Date() < deadline, (NSEvent.pressedMouseButtons & 1) != 0 {
            guard let next = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .appKitDefined],
                until: deadline,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                return
            }
            switch next.type {
            case .leftMouseDragged:
                let dx = next.locationInWindow.x - origin.x
                let dy = next.locationInWindow.y - origin.y
                if hypot(dx, dy) >= 2.0 {
                    window.performDrag(with: event)
                    return
                }
            case .leftMouseUp:
                return
            default:
                // Repost unrelated event and abort tracking so clicks/keys are never swallowed.
                NSApp.postEvent(next, atStart: true)
                return
            }
        }
    }
}

/// Native AppKit sidebar resize handle.
/// Crucially overrides `mouseDownCanMoveWindow = false` so dragging the divider
/// resizes the sidebar smoothly without ever dragging the host NSWindow.
public struct SidebarResizeHandleView: NSViewRepresentable {
    @Binding public var width: CGFloat
    public let minWidth: CGFloat
    public let maxWidth: CGFloat

    public init(width: Binding<CGFloat>, minWidth: CGFloat = 180, maxWidth: CGFloat = 380) {
        self._width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(width: $width, minWidth: minWidth, maxWidth: maxWidth)
    }

    public func makeNSView(context: Context) -> ResizeDividerNSView {
        let view = ResizeDividerNSView()
        let coordinator = context.coordinator
        view.onDragStart = { coordinator.currentWidth }
        view.onDragChanged = { newWidth in
            coordinator.applyWidth(newWidth)
        }
        return view
    }

    public func updateNSView(_ nsView: ResizeDividerNSView, context: Context) {
        context.coordinator.width = $width
        context.coordinator.minWidth = minWidth
        context.coordinator.maxWidth = maxWidth
    }

    @MainActor
    public final class Coordinator {
        var width: Binding<CGFloat>
        var minWidth: CGFloat
        var maxWidth: CGFloat

        init(width: Binding<CGFloat>, minWidth: CGFloat, maxWidth: CGFloat) {
            self.width = width
            self.minWidth = minWidth
            self.maxWidth = maxWidth
        }

        var currentWidth: CGFloat {
            width.wrappedValue
        }

        func applyWidth(_ newWidth: CGFloat) {
            let clamped = min(maxWidth, max(minWidth, newWidth))
            width.wrappedValue = clamped
        }
    }
}

public final class ResizeDividerNSView: NSView {
    public var onDragStart: (() -> CGFloat)?
    public var onDragChanged: ((CGFloat) -> Void)?

    private var initialMouseX: CGFloat = 0
    private var initialWidth: CGFloat = 224
    private var isDragging: Bool = false

    public override var mouseDownCanMoveWindow: Bool {
        false
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    public override func mouseDown(with event: NSEvent) {
        isDragging = true
        initialMouseX = NSEvent.mouseLocation.x
        initialWidth = onDragStart?() ?? 224
        NSCursor.resizeLeftRight.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let delta = NSEvent.mouseLocation.x - initialMouseX
        onDragChanged?(initialWidth + delta)
    }

    public override func mouseUp(with event: NSEvent) {
        isDragging = false
    }
}
