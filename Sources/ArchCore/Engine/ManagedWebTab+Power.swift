import AppKit
import Foundation
@preconcurrency import WebKit

extension ManagedWebTab {
    /// Public WebKit power-saving helper: suspends or resumes media playback when tab visibility changes.
    /// Defers safely if the page is currently suspended via `_suspendPage:` so WebKit never throws `NSInternalInconsistencyException`.
    public func setMediaPlaybackSuspended(_ suspended: Bool) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "mediaPlaybackSuspended") { [weak self] in
            guard let self else { return }
            self.webView.setAllMediaPlaybackSuspended(suspended) { [weak self] in
                guard !suspended else { return }
                Task { @MainActor [weak self] in
                    self?.resumeMutedAutoplayVideosIfNeeded()
                }
            }
        }
    }

    /// Synchronous audio check via WebKit's Private SPI (`_isPlayingAudio`).
    /// This is the single source of truth for "this tab is making sound right now" in synchronous
    /// call sites (tab switch, settings toggles, manual sleep); asynchronous call sites should
    /// prefer `isAudiblyPlaying()`, which also consults the public media playback state.
    public func isPlayingAudioNow() -> Bool {
        if runtime.isMuted {
            return false
        }
        let playing = WebKitSPI.isPlayingAudio(webView)
        if runtime.isPlayingAudio != playing {
            runtime.isPlayingAudio = playing
        }
        return playing
    }

    /// Refreshes `runtime.isPlayingAudio` from WebKit's `_isPlayingAudio` SPI (or DOM fallback)
    /// without introducing any polling timer (#82).
    public func refreshAudioPlaybackState(domHint: Bool? = nil) {
        let spiPlaying = WebKitSPI.isPlayingAudio(webView)
        let effective = spiPlaying || (domHint ?? false)
        if runtime.isPlayingAudio != effective {
            runtime.isPlayingAudio = effective
        }
        onAudioPlaybackStateChanged?(tabID, effective)
    }

    /// Mutes or unmutes this tab's audio output via `_setPageMuted:` (with JS fallback in Safe Mode, #82).
    public func setAudioMuted(_ muted: Bool) {
        runtime.isMuted = muted
        WebKitSPI.performOrDeferUntilResumed(webView, key: "audioMute") { [weak self] in
            guard let self else { return }
            let applied = WebKitSPI.setPageAudioMuted(muted, on: self.webView)
            if !applied {
                let js = """
                (() => {
                    for (const el of document.querySelectorAll('audio, video')) {
                        el.muted = \(muted ? "true" : "false");
                    }
                })();
                """
                self.webView.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
            }
        }
    }

    /// Synchronous sleep-disabler check via WebKit's Private SPI (`_hasSleepDisabler`).
    public func hasSleepDisablerNow() -> Bool {
        WebKitSPI.hasSleepDisabler(webView)
    }

    /// Unified "do not stop this tab" check for every power path: a tab counts as playing when
    /// either the SPI audio flag or the public media playback state says so. Checking both keeps
    /// background YouTube/music alive even when one signal momentarily disagrees (e.g. buffering).
    public func isAudiblyPlaying() async -> Bool {
        if isPlayingAudioNow() {
            return true
        }
        return await isMediaPlaying()
    }

    /// Queries WebKit's public media playback state so auto-sleep avoids interrupting background audio/video.
    public func isMediaPlaying() async -> Bool {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            return false
        }
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("requestMediaPlaybackState") {
                webView.requestMediaPlaybackState { state in
                    continuation.resume(returning: state == .playing)
                }
            }
            if !dispatched {
                continuation.resume(returning: false)
            }
        }
    }

    /// Marks the tab's first navigation as settled and schedules promotion of deferred
    /// throttling/suspension policies (`inactiveSchedulingPolicy`, `ShouldTakeNearSuspendedAssertions`,
    /// escalating timer throttling, Deep Page Suspend) after `hydrationGraceDelay` so SPAs
    /// (e.g. Muse, #64, #70, #90, #99) can finish post-shell fetch/IndexedDB/WebSocket hydration cleanly.
    internal func markInitialLoadSettled() {
        retryController.cancelCancelledLoadRecovery()
        (webView as? ArchWebView)?.loadingBackdrop = nil
        guard !hasSettledInitialLoad else { return }
        hasSettledInitialLoad = true

        guard Self.requiresHydrationGrace(for: latestExperimentalSettings) else {
            hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: webView,
                settings: latestExperimentalSettings,
                isInitialLoadSettled: true
            )
            return
        }

        if hydrationGraceDelay <= .zero {
            hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: webView,
                settings: latestExperimentalSettings,
                isInitialLoadSettled: true
            )
            return
        }

        hasCompletedHydrationGrace = false
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: false
        )
        suspendPolicyPromotionTask?.cancel()
        let delay = hydrationGraceDelay
        suspendPolicyPromotionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.suspendPolicyPromotionTask = nil
            self.hasCompletedHydrationGrace = true
            WebKitSPI.applyLivePreferences(
                to: self.webView,
                settings: self.latestExperimentalSettings,
                isInitialLoadSettled: self.isReadyForBackgroundThrottling
            )
        }
    }

    /// 認証リダイレクト（例: facebook.com/aymh/redirect-cycle → muse.ai）のように
    /// 中間ページの didFinish 直後に別ホストの本ページへ遷移した際、本体ロードとハイドレーションの
    /// 完了までタイマースロットリングや休眠を抑止し直す (#130)。
    internal func resetInitialLoadProtectionForCrossHostTransition() {
        suspendPolicyPromotionTask?.cancel()
        suspendPolicyPromotionTask = nil
        hasSettledInitialLoad = false
        hasCompletedHydrationGrace = !Self.requiresHydrationGrace(for: latestExperimentalSettings)
        crossHostProtectionResetCount += 1
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: false
        )
    }

    /// Delegates experimental WebKit SPI preference updates to the isolated `WebKitSPI` module.
    public func applyExperimentalSettings(_ settings: ExperimentalEngineSettings) {
        if !settings.masterSPIEnabled { removeResourceObserver() }
        latestExperimentalSettings = settings
        applyWebInspectorSetting()
        if !Self.requiresHydrationGrace(for: settings) {
            suspendPolicyPromotionTask?.cancel()
            suspendPolicyPromotionTask = nil
            hasCompletedHydrationGrace = true
        }
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: settings,
            isInitialLoadSettled: isReadyForBackgroundThrottling
        )
    }

    /// 休眠中の `WKWebView` への書き込みは例外になり、メインキューが止まる (#199)。復帰後に最新の値を反映する。
    private func applyWebInspectorSetting() {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "webInspector") { [weak self] in
            guard let self else { return }
            let enabled = self.latestExperimentalSettings.enableWebInspector
            if self.webView.isInspectable != enabled {
                self.webView.isInspectable = enabled
            }
        }
    }

    /// ユーザーがタブを前面で選択・操作したことを記録する (#162)。
    public func markActivatedByUser() {
        hasBeenActivatedByUser = true
    }

    /// 暖気・ハイドレーション待機が完了した際に、残りの猶予タイマーを前倒し完了する (#162)。
    public func finishHydrationGraceEarlyForWarmFreeze() {
        suspendPolicyPromotionTask?.cancel()
        suspendPolicyPromotionTask = nil
        hasCompletedHydrationGrace = true
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: latestExperimentalSettings,
            isInitialLoadSettled: isReadyForBackgroundThrottling
        )
    }

    internal var isActivatedInteractiveSite: Bool {
        guard hasBeenActivatedByUser else { return false }
        let host = (webView.url ?? runtime.url)?.host?.lowercased() ?? ""
        let interactiveHosts = ["chatgpt.com", "gemini.google.com", "claude.ai", "muse.ai"]
        return interactiveHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// AI チャット等の対話型 SPA が現在ストリーミング応答を生成中かを軽量 DOM 検査で判定する (#162)。
    /// 未操作の暖気タブでは生成中になり得ないため即座に `false` を返し、
    /// 判定不能（JS 評価失敗等）な場合は応答中断を防ぐため安全側（`true`）へ倒す。
    public func isLikelyGeneratingInteractiveResponse() async -> Bool {
        guard isActivatedInteractiveSite else { return false }
        if webView.isLoading { return true }
        if WebKitSPI.isSuspendedOrSuspending(webView) { return false }

        let probeJS = """
        (() => {
            const selectors = [
                'button[data-testid="stop-button"]',
                'button[aria-label*="Stop" i]',
                'button[aria-label*="停止"]',
                '.result-streaming',
                '[data-is-streaming="true"]',
                '[aria-busy="true"]'
            ];
            for (const sel of selectors) {
                for (const el of document.querySelectorAll(sel)) {
                    if (el.getClientRects().length && getComputedStyle(el).visibility !== "hidden") return true;
                }
            }
            return false;
        })();
        """
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("isLikelyGeneratingInteractiveResponse") {
                webView.evaluateJavaScript(probeJS, in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: (value as? Bool) ?? false)
                    case .failure:
                        // 判定に失敗した場合は安全側（生成中扱い）にして応答中断を防ぐ
                        continuation.resume(returning: true)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: true)
            }
        }
    }

    /// スクリプトの読み込みや再試行が続いているか (#184)。判定できない場合は凍結を見送る側に倒す。
    public func hasPendingScriptWork() async -> Bool {
        if WebKitSPI.isSuspendedOrSuspending(webView) { return false }
        return await withCheckedContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("hasPendingScriptWork") {
                webView.evaluateJavaScript("window.__archScriptsBusy?.() === true", in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: (value as? Bool) ?? false)
                    case .failure:
                        continuation.resume(returning: true)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: true)
            }
        }
    }

    /// Warm-and-Freeze (#162): 暖気・ハイドレーション完了済みの非表示タブを
    /// WebKit `_suspendPage:` で完全凍結し、CPU 起床ゼロ・タイル VRAM 解放のまま即復帰可能にする。
    @discardableResult
    public func freezeForWarmStandby(settings: ExperimentalEngineSettings) async -> Bool {
        guard settings.masterSPIEnabled,
              !WebKitSPI.isSafeModeActive,
              hasSettledInitialLoad,
              !webView.isLoading,
              !isPlayingAudioNow() else {
            return false
        }

        finishHydrationGraceEarlyForWarmFreeze()

        var standbySettings = settings
        standbySettings.disableAggressiveTileRetention = true
        standbySettings.enableBackgroundAnimationFreeze = true
        WebKitSPI.applyLivePreferences(
            to: webView,
            settings: standbySettings,
            isInitialLoadSettled: true
        )
        // アニメーションを止めてから `_suspendPage:` を実行（ホスト退避は WebKitSPI 側で自動実施）
        WebKitSPI.setBackgroundState(
            isBackground: true,
            for: webView,
            settings: {
                var animOnly = standbySettings
                animOnly.enableDeepPageSuspend = false
                return animOnly
            }(),
            isAudible: false,
            isInitialLoadSettled: true,
            deepSuspendGrace: .zero
        )
        return await WebKitSPI.suspendPage(webView)
    }

    /// Delegates background animation freeze & optional deep page suspend to `WebKitSPI`.
    /// `isAudible` carries BrowserStore's grace-aware audible judgment so Deep Page Suspend
    /// honors the same exemption as every other power-saving path.
    /// Holds off background throttling/freezing until BOTH initial navigation AND SPA hydration
    /// grace complete (`isReadyForBackgroundThrottling`), preventing brief app focus loss during
    /// cold SPA boot from freezing hydration (#99).
    public func setBackgroundPowerState(
        _ isBackground: Bool,
        settings: ExperimentalEngineSettings,
        isAudible: Bool = false,
        allowDeepPageSuspend: Bool = true,
        deepSuspendGrace: Duration = WebKitSPI.defaultDeepSuspendGraceDelay
    ) {
        latestExperimentalSettings = settings
        var effective = settings
        // 生成中の応答やWebSocketをタブ切替で中断しない（未操作の暖気専用タブは対象外）。
        let interactive = isActivatedInteractiveSite
        if interactive { effective.enableBackgroundAnimationFreeze = false }
        if interactive || !allowDeepPageSuspend || (isBackground && webView.isLoading) {
            effective.enableDeepPageSuspend = false
            if isBackground && webView.isLoading {
                effective.enableBackgroundAnimationFreeze = false
            }
        }
        WebKitSPI.setBackgroundState(
            isBackground: isBackground,
            for: webView,
            settings: effective,
            isAudible: isAudible,
            isInitialLoadSettled: isReadyForBackgroundThrottling,
            deepSuspendGrace: deepSuspendGrace
        )
    }

    public func spiDiagnostics() -> WebKitTabDiagnostics {
        WebKitSPI.inspectTab(webView)
    }
}
