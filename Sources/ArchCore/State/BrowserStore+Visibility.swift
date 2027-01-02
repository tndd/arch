import AppKit
import SwiftUI

extension BrowserStore {
    internal static func detectSystemDarkMode() -> Bool {
        if let app = NSApp {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    internal func startSystemAppearanceObserver() {
        refreshSystemDarkMode()
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                self?.refreshSystemDarkMode()
            }
        }
    }

    public func refreshSystemDarkMode() {
        let nowDark = Self.detectSystemDarkMode()
        if isSystemDarkMode != nowDark {
            isSystemDarkMode = nowDark
        }
    }

    /// Cleanly dismisses transient URL-bar popovers before tab/space switches, URL navigation,
    /// overlay presentations, or app deactivation so macOS never leaves an orphaned NSPopover window.
    public func dismissTransientPopovers() {
        if isSiteControlPresented {
            isSiteControlPresented = false
        }
        if translator.isPopoverPresented {
            translator.isPopoverPresented = false
        }
    }

    public func handleAppWillResignActive() {
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        dismissTransientPopovers()
        isAppActive = false
        recordDiagnosticBreadcrumb("appWillResignActive")
        logBehavior("appWillResignActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "appResignActive")
    }

    public func handleScreensDidSleep() {
        guard isScreenAwake else { return }
        isScreenAwake = false
        logBehavior("screensDidSleep", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "screensDidSleep")
    }

    public func handleSystemDidWake() {
        recordDiagnosticBreadcrumb("systemDidWake")
        logBehavior("systemDidWake", tabID: activeTab?.id, spaceID: activeSpaceID,
                    detail: "screen=\(isScreenAwake) session=\(isUserSessionActive) active=\(NSApp?.isActive ?? false)")
        // クラムシェル復帰では didWake が screensDidWake より先着することがあるため、
        // 画面・セッション復帰後まで取りこぼさないよう再確認タスクも予約する (#122)。
        guard !stoppedTabsForWindowClose, !isFullScreenTransitionInProgress, let app = NSApp else { return }
        if app.isActive {
            isAppActive = true
            if isUserSessionActive && isScreenAwake {
                hasVisibleMainWindow = Self.hasLiveVisibleBrowserWindow(in: app.windows, allowActiveKeyFallback: true)
                reconcileForegroundVisibility(reason: "systemDidWake")
            }
            scheduleActivationVisibilityRecoveryIfNeeded()
        }
    }

    public func handleScreensDidWake() {
        guard !isScreenAwake else { return }
        isScreenAwake = true
        logBehavior("screensDidWake", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "screensDidWake")
    }

    public func handleSessionDidResignActive() {
        guard isUserSessionActive else { return }
        isUserSessionActive = false
        logBehavior("sessionDidResignActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "sessionResignActive")
    }

    public func handleSessionDidBecomeActive() {
        guard !isUserSessionActive else { return }
        isUserSessionActive = true
        logBehavior("sessionDidBecomeActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "sessionBecomeActive")
    }

    public func handleMainWindowOcclusionChanged(isVisible: Bool) {
        if isVisible {
            activationVisibilityRecoveryTask?.cancel()
            activationVisibilityRecoveryTask = nil
        }
        guard hasVisibleMainWindow != isVisible else { return }
        hasVisibleMainWindow = isVisible
        recordDiagnosticBreadcrumb(isVisible ? "windowVisible" : "windowOccluded")
        logBehavior(isVisible ? "windowVisible" : "windowOccluded", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: isVisible ? "windowVisible" : "windowOccluded")
    }

    public func handleFullScreenTransitionChanged(inProgress: Bool) {
        isFullScreenTransitionInProgress = inProgress
        if !inProgress { video.refreshPanel() }
        syncHangWatchdogState()
    }

    /// Unified foreground/background power transition driven by app activation, display sleep,
    /// screen lock, window occlusion, and last-window-close state. Preserves the audible tab grace exemption.
    // アプリの切替・画面消灯・Space移動だけで選択タブを深い休眠に入れない。
    internal var inactiveWindowSettings: ExperimentalEngineSettings {
        var settings = effectiveExperimentalSettings
        settings.enableDeepPageSuspend = false
        return settings
    }

    internal func reconcileForegroundVisibility(reason: String) {
        let nowVisible = isBrowserForegroundVisible
        let previousVisible = lastForegroundVisible
        lastForegroundVisible = nowVisible

        if !nowVisible {
            syncHangWatchdogState()
            guard !stoppedTabsForWindowClose else { return }
            for id in visibleTabIDs {
                guard let managed = managedTabs[id] else { continue }
                let audible = isAudibleTab(id)
                if audible {
                    tabActivity[id].isSilentlyBackgrounded = false
                } else {
                    if powerSettings.pauseMediaInBackgroundTabs {
                        managed.setMediaPlaybackSuspended(true)
                    }
                    tabActivity[id].isSilentlyBackgrounded = true
                }
                // Same grace-aware handoff as tab switching: Deep Page Suspend must not re-decide
                // audibility on an instant snapshot after the store already granted the exemption.
                managed.setBackgroundPowerState(true, settings: inactiveWindowSettings, isAudible: audible)
            }
        } else {
            syncHangWatchdogState()
            if !previousVisible {
                resumeActiveTabIfNeeded()
            }
        }
    }

    /// Called when macOS is about to sleep. With `quitOnSystemSleep` on, Arch terminates through
    /// the normal path (applicationWillTerminate → saveImmediately), so nothing stays resident
    /// across sleep / DarkWake cycles and tabs restore on next launch.
    public func handleSystemWillSleep() {
        recordDiagnosticBreadcrumb("systemWillSleep")
        logBehavior("systemWillSleep", detail: powerSettings.quitOnSystemSleep ? "willQuit" : "settingOff")
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        warmup.cancelFavoritePrewarm()
        warmup.cancelHoverPrewarm()
        guard powerSettings.quitOnSystemSleep else {
            // 終了しない設定の場合も、スリープ前に状態を書き出し保留タスクを整理して復帰時の不整合を抑える (#122)。
            saveImmediately()
            return
        }
        terminationDetail = "sleepQuit"
        saveImmediately()
        behaviorLogger.close()
        NSApp.terminate(nil)
    }

    /// Returns true if any non-panel, non-settings browser window is currently visible,
    /// unminiaturized, and either reports `.visible` occlusion OR is actively key/main while
    /// the app is foregrounded (covers macOS 15 fullscreen Space-return occlusion lag, #97).
    public static func hasLiveVisibleBrowserWindow(
        in windows: [NSWindow],
        allowActiveKeyFallback: Bool = false
    ) -> Bool {
        windows.contains { win in
            guard !(win is NSPanel),
                  win.frameAutosaveName != "ArchSettingsWindow",
                  win.isVisible,
                  !win.isMiniaturized else {
                return false
            }
            if win.occlusionState.contains(.visible) {
                return true
            }
            return allowActiveKeyFallback && (win.isKeyWindow || win.isMainWindow)
        }
    }

    public func handleAppDidBecomeActive() {
        isAppActive = true
        recordDiagnosticBreadcrumb("appDidBecomeActive")
        if !hasVisibleMainWindow, !stoppedTabsForWindowClose,
           Self.hasLiveVisibleBrowserWindow(in: NSApp.windows) {
            // Recover immediately if macOS delayed/dropped didChangeOcclusionStateNotification
            // when switching back from a fullscreen Space (#62).
            hasVisibleMainWindow = true
        }
        logBehavior("appDidBecomeActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        recordDiagnosticBreadcrumb("activation.appearance")
        refreshSystemDarkMode()
        recordDiagnosticBreadcrumb("activation.visibility")
        // While the last-window-close stop is in effect there is no window to show
        // the visible tab in, so activation alone must not resume it (`isBrowserForegroundVisible`
        // remains false while `stoppedTabsForWindowClose` is true).
        reconcileForegroundVisibility(reason: "appBecomeActive")
        recordDiagnosticBreadcrumb("activation.window")
        for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
            if window.ignoresMouseEvents {
                window.ignoresMouseEvents = false
            }
        }
        if NSApp.keyWindow == nil,
           let main = NSApp.windows.first(where: {
               !( $0 is NSPanel)
                   && $0.frameAutosaveName != "ArchSettingsWindow"
                   && $0.isVisible
                   && !$0.isMiniaturized
                   && $0.attachedSheet == nil
           }) {
            main.makeKey()
        }
        scheduleActivationVisibilityRecoveryIfNeeded()
        archiveStaleFlowTabs()
        recordDiagnosticBreadcrumb("activation.completed")
    }

    /// When switching back to a fullscreen Space, macOS often posts `appDidBecomeActive`
    /// while the Space slide animation is still in progress and `occlusionState` is still
    /// hidden. Re-check across the slide window so `hasVisibleMainWindow` never stays stuck
    /// `false` leaving the active tab deep-suspended (#97).
    internal func scheduleActivationVisibilityRecoveryIfNeeded() {
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        guard isAppActive, !hasVisibleMainWindow, !stoppedTabsForWindowClose else { return }

        activationVisibilityRecoveryTask = Task { @MainActor [weak self] in
            let checkpointsMs = [180, 500, 1000]
            var elapsed = 0
            for targetMs in checkpointsMs {
                let delta = max(0, targetMs - elapsed)
                elapsed = targetMs
                try? await Task.sleep(for: .milliseconds(delta))
                guard !Task.isCancelled, let self else { return }
                guard self.isAppActive, !self.hasVisibleMainWindow, !self.stoppedTabsForWindowClose else {
                    self.activationVisibilityRecoveryTask = nil
                    return
                }
                let allowKeyFallback = (targetMs >= 500 && NSApp.isActive)
                if Self.hasLiveVisibleBrowserWindow(in: NSApp.windows, allowActiveKeyFallback: allowKeyFallback) {
                    self.hasVisibleMainWindow = true
                    self.activationVisibilityRecoveryTask = nil
                    self.logBehavior(
                        "windowVisible",
                        tabID: self.activeTab?.id,
                        spaceID: self.activeSpaceID,
                        detail: "recoveredAfterActivation+\(targetMs)ms"
                    )
                    self.reconcileForegroundVisibility(reason: "activationVisibilityRecovery")
                    return
                }
            }
            self?.activationVisibilityRecoveryTask = nil
        }
    }

    /// A main window appeared. When the previous window state was "last window closed,
    /// all tabs stopped", the visible tab resumes through the same path as app
    /// activation. App activation alone cannot cover this: closing every window
    /// leaves Arch the active app, so reopening a window fires no become-active.
    public func handleMainWindowAppeared() {
        openMainWindowCount += 1
        hasVisibleMainWindow = true
        if stoppedTabsForWindowClose {
            stoppedTabsForWindowClose = false
            lastForegroundVisible = false
            reconcileForegroundVisibility(reason: "windowAppeared")
        }
        syncIdleSleepMonitorState()
        syncHangWatchdogState()
        if openMainWindowCount == 1 {
            warmup.scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(500))
        }
    }

    /// A main window disappeared. Only the last one matters: the app itself stays
    /// resident (the normal macOS arrangement), but no page work may continue with
    /// no window to show it in, so every loaded tab is stopped.
    public func handleMainWindowDisappeared() {
        openMainWindowCount = max(0, openMainWindowCount - 1)
        guard openMainWindowCount == 0, !stoppedTabsForWindowClose else { return }
        stopAllTabsForWindowClose()
    }

    /// Stops every loaded tab because the last window closed. Unlike the
    /// backgrounding paths there is no audible exemption: closing the window is the
    /// user's explicit instruction, so even a playing tab (e.g. a favorite YouTube
    /// tile left visible — favorites have no close of their own and the visible tab
    /// is exempt from every other power path) is silenced. Tabs stay loaded and are
    /// not reset, so a reopened window returns through `resumeActiveTabIfNeeded`
    /// without a reload.
    internal func stopAllTabsForWindowClose() {
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        warmup.cancelFavoritePrewarm()
        warmup.cancelHoverPrewarm()
        video.end()
        stoppedTabsForWindowClose = true
        lastForegroundVisible = false
        stopIdleSleepMonitor()
        syncHangWatchdogState()
        for (tabID, managed) in managedTabs {
            managed.setMediaPlaybackSuspended(true)
            managed.setBackgroundPowerState(true, settings: effectiveExperimentalSettings, isAudible: false)
            tabActivity[tabID].isSilentlyBackgrounded = true
        }
        logBehavior("windowClosed", detail: "stopped \(managedTabs.count) tab\(managedTabs.count == 1 ? "" : "s")")
    }
}
