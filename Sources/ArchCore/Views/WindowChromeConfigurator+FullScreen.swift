import AppKit

extension WindowChromeConfigurator.Coordinator {
    internal func installWindowVisibilityObservers(for window: NSWindow) {
        let visibilityNames: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        let visibilityTokens = visibilityNames.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self] _ in
                // Task はメインキューが止まると実行されないので、監視の再開だけはその場で行う。
                MainActor.assumeIsolated {
                    self?.onWindowVisibilityEvent?()
                    Task { @MainActor [weak self] in
                        self?.notifyWindowVisibility()
                    }
                }
            }
        }
        resources.replaceNotificationObservers(for: "windowVisibility", with: visibilityTokens)

        var fullScreenTokens: [NSObjectProtocol] = []
        fullScreenTokens.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleFullScreenTransitionWillBegin(enteringFullScreen: true)
                }
            }
        )
        fullScreenTokens.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleFullScreenTransitionWillBegin(enteringFullScreen: false)
                }
            }
        )
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            fullScreenTokens.append(
                NotificationCenter.default.addObserver(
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
            )
        }
        resources.replaceNotificationObservers(for: "fullScreen", with: fullScreenTokens)

        if !resources.hasWorkspaceObserver {
            let spaceToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onWindowVisibilityEvent?()
                    Task { @MainActor [weak self] in
                        self?.handleActiveSpaceChanged()
                    }
                }
            }
            resources.setWorkspaceObserver(spaceToken)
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
        let task = Task { @MainActor [weak self] in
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
        resources.setTask(task, for: .spaceSettleCheck)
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
        resources.cancelTask(for: .occlusionDebounce)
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
        let guardTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, let self, self.isInFullScreenTransition else { return }
            self.recoverMissingFullScreenNotification()
        }
        resources.setTask(guardTask, for: .fullScreenTransitionGuard)
    }

    internal func recoverMissingFullScreenNotification() {
        guard isInFullScreenTransition else { return }
        resources.cancelTask(for: .fullScreenTransitionGuard)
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
        resources.cancelTask(for: .fullScreenTransitionGuard)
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
}
