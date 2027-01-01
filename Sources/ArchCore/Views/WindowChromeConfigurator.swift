import AppKit
import SwiftUI
@preconcurrency import WebKit

/// `WindowChromeConfigurator.Coordinator` が保持する通知オブザーバ・イベントモニタ・`Task` を
/// 一括管理し、`deinit` で確実に解放するためのリソースコンテナ (#151)。
internal final class WindowChromeResourceBag {
    enum TaskSlot: Hashable {
        case occlusionDebounce
        case spaceSettleCheck
        case fullScreenTransitionGuard
    }

    nonisolated(unsafe) private var eventMonitors: [String: Any] = [:]
    nonisolated(unsafe) private var notificationObserverGroups: [String: [NSObjectProtocol]] = [:]
    nonisolated(unsafe) private var workspaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var tasks: [TaskSlot: Task<Void, Never>] = [:]

    @MainActor
    func hasEventMonitor(for key: String) -> Bool {
        eventMonitors[key] != nil
    }

    @MainActor
    func setEventMonitor(_ monitor: Any?, for key: String) {
        if let existing = eventMonitors.removeValue(forKey: key) {
            NSEvent.removeMonitor(existing)
        }
        if let monitor {
            eventMonitors[key] = monitor
        }
    }

    @MainActor
    func hasNotificationObservers(for group: String) -> Bool {
        !(notificationObserverGroups[group]?.isEmpty ?? true)
    }

    @MainActor
    func replaceNotificationObservers(for group: String, with tokens: [NSObjectProtocol]) {
        if let existing = notificationObserverGroups.removeValue(forKey: group) {
            for observer in existing {
                NotificationCenter.default.removeObserver(observer)
            }
        }
        notificationObserverGroups[group] = tokens
    }

    @MainActor
    var hasWorkspaceObserver: Bool {
        workspaceObserver != nil
    }

    @MainActor
    func setWorkspaceObserver(_ token: NSObjectProtocol?) {
        if let existing = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(existing)
        }
        workspaceObserver = token
    }

    @MainActor
    func setTask(_ task: Task<Void, Never>?, for slot: TaskSlot) {
        tasks[slot]?.cancel()
        tasks[slot] = task
    }

    @MainActor
    func cancelTask(for slot: TaskSlot) {
        tasks.removeValue(forKey: slot)?.cancel()
    }

    deinit {
        for task in tasks.values {
            task.cancel()
        }
        for monitor in eventMonitors.values {
            NSEvent.removeMonitor(monitor)
        }
        for group in notificationObserverGroups.values {
            for observer in group {
                NotificationCenter.default.removeObserver(observer)
            }
        }
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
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
    public var isSidebarAutoHideSuspendedProvider: (() -> Bool)?
    public var shouldHideStandardWindowButtons: Bool
    public var onNavigateBack: (() -> Void)?
    public var onNavigateForward: (() -> Void)?
    public var onWindowOcclusionChanged: ((Bool) -> Void)?
    public var onFullScreenTransitionChanged: ((Bool) -> Void)?
    public var onFullScreenChanged: ((Bool) -> Void)?
    public var onSidebarPeekChanged: ((Bool) -> Void)?
    public var onDiagnostic: ((String, String) -> Void)?
    /// 遮蔽や Space の通知を受けた瞬間に同期で呼ぶ。停止監視の再開に使う。
    public var onWindowVisibilityEvent: (() -> Void)?

    public init(
        isWindowTranslucent: Bool = false,
        sidebarWidth: CGFloat = 224,
        isCompactSidebarMode: Bool = false,
        isSidebarPeekVisible: Bool = false,
        isSidebarAutoHideSuspended: Bool = false,
        isSidebarAutoHideSuspendedProvider: (() -> Bool)? = nil,
        shouldHideStandardWindowButtons: Bool = false,
        onNavigateBack: (() -> Void)? = nil,
        onNavigateForward: (() -> Void)? = nil,
        onWindowOcclusionChanged: ((Bool) -> Void)? = nil,
        onFullScreenTransitionChanged: ((Bool) -> Void)? = nil,
        onFullScreenChanged: ((Bool) -> Void)? = nil,
        onSidebarPeekChanged: ((Bool) -> Void)? = nil,
        onDiagnostic: ((String, String) -> Void)? = nil,
        onWindowVisibilityEvent: (() -> Void)? = nil
    ) {
        self.isWindowTranslucent = isWindowTranslucent
        self.sidebarWidth = sidebarWidth
        self.isCompactSidebarMode = isCompactSidebarMode
        self.isSidebarPeekVisible = isSidebarPeekVisible
        self.isSidebarAutoHideSuspended = isSidebarAutoHideSuspended
        self.isSidebarAutoHideSuspendedProvider = isSidebarAutoHideSuspendedProvider
        self.shouldHideStandardWindowButtons = shouldHideStandardWindowButtons
        self.onNavigateBack = onNavigateBack
        self.onNavigateForward = onNavigateForward
        self.onWindowOcclusionChanged = onWindowOcclusionChanged
        self.onFullScreenTransitionChanged = onFullScreenTransitionChanged
        self.onFullScreenChanged = onFullScreenChanged
        self.onSidebarPeekChanged = onSidebarPeekChanged
        self.onDiagnostic = onDiagnostic
        self.onWindowVisibilityEvent = onWindowVisibilityEvent
    }

    public func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            sidebarWidth: sidebarWidth,
            isCompactSidebarMode: isCompactSidebarMode,
            isSidebarPeekVisible: isSidebarPeekVisible,
            isSidebarAutoHideSuspended: isSidebarAutoHideSuspended,
            isSidebarAutoHideSuspendedProvider: isSidebarAutoHideSuspendedProvider,
            shouldHideStandardWindowButtons: shouldHideStandardWindowButtons,
            onNavigateBack: onNavigateBack,
            onNavigateForward: onNavigateForward,
            onWindowOcclusionChanged: onWindowOcclusionChanged,
            onFullScreenTransitionChanged: onFullScreenTransitionChanged,
            onFullScreenChanged: onFullScreenChanged,
            onSidebarPeekChanged: onSidebarPeekChanged,
            onDiagnostic: onDiagnostic
        )
        coordinator.onWindowVisibilityEvent = onWindowVisibilityEvent
        return coordinator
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
        coordinator.isSidebarAutoHideSuspendedProvider = isSidebarAutoHideSuspendedProvider
        coordinator.shouldHideStandardWindowButtons = shouldHideStandardWindowButtons
        coordinator.onNavigateBack = onNavigateBack
        coordinator.onNavigateForward = onNavigateForward
        coordinator.onWindowOcclusionChanged = onWindowOcclusionChanged
        coordinator.onFullScreenTransitionChanged = onFullScreenTransitionChanged
        coordinator.onFullScreenChanged = onFullScreenChanged
        coordinator.onSidebarPeekChanged = onSidebarPeekChanged
        coordinator.onDiagnostic = onDiagnostic
        coordinator.onWindowVisibilityEvent = onWindowVisibilityEvent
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
        internal weak var configuredWindow: NSWindow?
        var sidebarWidth: CGFloat
        var isCompactSidebarMode: Bool
        var isSidebarPeekVisible: Bool
        var isSidebarAutoHideSuspended: Bool
        var isSidebarAutoHideSuspendedProvider: (() -> Bool)?
        var shouldHideStandardWindowButtons: Bool

        private var effectiveSidebarAutoHideSuspended: Bool {
            isSidebarAutoHideSuspendedProvider?() ?? isSidebarAutoHideSuspended
        }
        var desiredWindowTranslucent: Bool = false
        internal var lastAppliedWindowTranslucent: Bool?
        internal var lastAppliedHideButtons: Bool?
        var onNavigateBack: (() -> Void)?
        var onNavigateForward: (() -> Void)?
        var onWindowOcclusionChanged: ((Bool) -> Void)?
        var onFullScreenTransitionChanged: ((Bool) -> Void)?
        var onFullScreenChanged: ((Bool) -> Void)?
        var onSidebarPeekChanged: ((Bool) -> Void)?
        var onDiagnostic: ((String, String) -> Void)?
        var onWindowVisibilityEvent: (() -> Void)?
        internal let resources = WindowChromeResourceBag()
        /// True while AppKit is animating native fullscreen entry or exit so occlusion
        /// changes and window-chrome mutations mid-transition never freeze/suspend the window (#97).
        internal var isInFullScreenTransition = false
        /// Tracks the last reported fullscreen state so we only notify SwiftUI on transitions.
        internal var transitionRevision = 0
        internal var lastReportedFullScreen = false
        /// Debounce window occlusion->hidden transitions so fullscreen Space switch animations
        /// never freeze/suspend the active tab mid-transition (#62).
        internal static let occlusionHideDebounce: Duration = .milliseconds(250)

        init(
            sidebarWidth: CGFloat = 224,
            isCompactSidebarMode: Bool = false,
            isSidebarPeekVisible: Bool = false,
            isSidebarAutoHideSuspended: Bool = false,
            isSidebarAutoHideSuspendedProvider: (() -> Bool)? = nil,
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
            self.isSidebarAutoHideSuspendedProvider = isSidebarAutoHideSuspendedProvider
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

        internal func applyWindowOpacityAndBackground(window: NSWindow, isWindowTranslucent: Bool) {
            let desiredOpaque = !isWindowTranslucent
            let desiredBackgroundColor: NSColor = isWindowTranslucent ? .clear : .windowBackgroundColor
            if window.isOpaque != desiredOpaque {
                window.isOpaque = desiredOpaque
            }
            if window.backgroundColor != desiredBackgroundColor {
                window.backgroundColor = desiredBackgroundColor
            }
        }

        internal func updateStandardWindowButtonsVisibility(hidden: Bool, window overrideWindow: NSWindow? = nil) {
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

        internal func updateReportedFullScreen(_ isFS: Bool) {
            guard lastReportedFullScreen != isFS else { return }
            lastReportedFullScreen = isFS
            onFullScreenChanged?(isFS)
        }

        private func installSidebarEdgeHoverMonitorIfNeeded() {
            guard !resources.hasEventMonitor(for: "sidebarEdgeHover") else { return }
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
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
                       !self.effectiveSidebarAutoHideSuspended,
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
                       !self.effectiveSidebarAutoHideSuspended,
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
            resources.setEventMonitor(monitor, for: "sidebarEdgeHover")
        }

        internal func notifyWindowVisibility() {
            if isInFullScreenTransition {
                resources.cancelTask(for: .occlusionDebounce)
                return
            }

            guard let application = NSApp else { return }
            let anyBrowserWindowVisible = BrowserStore.hasLiveVisibleBrowserWindow(in: application.windows)
            if anyBrowserWindowVisible {
                resources.cancelTask(for: .occlusionDebounce)
                onWindowOcclusionChanged?(true)
                return
            }

            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.occlusionHideDebounce)
                guard !Task.isCancelled, let self, !self.isInFullScreenTransition else { return }
                self.resources.cancelTask(for: .occlusionDebounce)
                let stillHidden = !BrowserStore.hasLiveVisibleBrowserWindow(in: NSApp.windows)
                if stillHidden {
                    self.onWindowOcclusionChanged?(false)
                }
            }
            resources.setTask(task, for: .occlusionDebounce)
        }

        private func installInteractionRecoveryObserversIfNeeded() {
            guard !resources.hasNotificationObservers(for: "interactionRecovery") else { return }
            let names: [Notification.Name] = [
                NSMenu.didEndTrackingNotification,
                NSPopover.didCloseNotification,
                NSWindow.didEndSheetNotification
            ]
            let tokens = names.map { name in
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.restoreWindowInteractivityIfNeeded()
                    }
                }
            }
            resources.replaceNotificationObservers(for: "interactionRecovery", with: tokens)
        }

        /// Guard against macOS menu/popover/sheet dismissal leaving the browser window
        /// ignoring mouse events or stranded without key focus.
        internal func restoreWindowInteractivityIfNeeded() {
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
            if !resources.hasEventMonitor(for: "mouseButtons") {
                let monitor = NSEvent.addLocalMonitorForEvents(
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
                resources.setEventMonitor(monitor, for: "mouseButtons")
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
