import AppKit
import ArchObjCBridge
import Foundation
import ObjectiveC.runtime
@preconcurrency import WebKit


// MARK: - Per-WebView Serialized Suspend/Resume State Machine

@MainActor
private final class PageSuspendController {
    enum DesiredState {
        case active
        case suspended
    }

    var desiredState: DesiredState = .active
    var isKnownSuspended: Bool = false
    var isTransitioning: Bool = false
    var animationsPaused: Bool = false
    var isTornDown: Bool = false
    var pendingSuspendTask: Task<Void, Never>?

    var orderedPendingActions: [@MainActor () -> Void] = []
    var coalescedDeferredActions: [String: @MainActor () -> Void] = [:]
    var coalescedOrder: [String] = []
    var resumeWaiters: [CheckedContinuation<Void, Never>] = []
    var transitionWaiters: [CheckedContinuation<Void, Never>] = []

    func enqueueCoalesced(key: String, action: @escaping @MainActor () -> Void) {
        if coalescedDeferredActions[key] == nil {
            coalescedOrder.append(key)
        }
        coalescedDeferredActions[key] = action
    }
}

internal final class OneShotBoolContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Bool) {
        let cont = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        cont?.resume(returning: value)
    }
}

// MARK: - Strictly Isolated WebKit Private SPI Bridge

/// The ONLY file in ArchCore that touches WebKit Private SPIs (`_WKFeature`, `WKPreferences` / `WKWebView` private selectors).
/// Every dispatch verifies:
///   1. `!SPISafeModeGuard.shared.isSafeModeActive`
///   2. Feature flag enabled in `ExperimentalEngineSettings`
///   3. Runtime `responds(to:)` AND exact ObjC `method_getTypeEncoding` prefix check before typed `@convention(c)` call
///   4. Native Objective-C `@try / @catch` firewall (`ArchObjCTryPerform`) so `NSException`s can NEVER corrupt `SwiftUI.Update`.
@MainActor
public enum WebKitSPI {
    internal static var cachedFeaturesByKey: [String: NSObject]?
    /// Weak-keyed per-WKWebView serialized state controllers preventing `_suspendPage:` / `_resumePage:` races
    /// and deferring/queuing WKWebView operations that would otherwise trigger `THROW_IF_SUSPENDED`.
    private static let suspendControllers = NSMapTable<WKWebView, PageSuspendController>.weakToStrongObjects()
    /// テストで `_resumePage:` 等のタイムアウト・失敗経路を再現するための差し替えフック（本番は nil）。
    internal static var boolCompletionOverrideForTesting: ((WKWebView, String) async -> Bool)?

    /// Optional diagnostic hook invoked on suspend/resume transitions for BehaviorLog (#97, #99).
    private static func report(_ view: WKWebView, _ kind: String, _ detail: String) {
        (view as? ArchWebView)?.onPowerTransition?(kind, detail)
    }

    public static var isSafeModeActive: Bool {
        SPISafeModeGuard.shared.isSafeModeActive
    }

    public static var safeModeReason: String? {
        SPISafeModeGuard.shared.safeModeReason
    }

    public static func beginLaunchGuard(nearStateFile stateFileURL: URL) {
        let sentinelURL = stateFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("spi_boot_sentinel.json")
        let cliSafe = CommandLine.arguments.contains("--safe-mode")
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        SPISafeModeGuard.shared.beginLaunchSession(
            sentinelURL: sentinelURL,
            forceSafeMode: cliSafe || optionHeld
        )
    }

    public static func markLaunchStable() {
        SPISafeModeGuard.shared.markLaunchStable()
    }

    public static func resetSafeMode() {
        SPISafeModeGuard.shared.resetSafeMode()
    }

    // MARK: - Objective-C Exception Firewall

    /// Executes a WebKit / AppKit call inside an Objective-C `@try/@catch` boundary so any
    /// `NSInternalInconsistencyException` is safely trapped without unwinding through SwiftUI frames.
    @discardableResult
    public static func performSafely(_ label: String = "", _ action: () -> Void) -> Bool {
        ArchObjCTryPerform(action) == nil
    }

    public static func tryPerformObjC(_ action: () throws -> Void) throws {
        var swiftError: Error?
        if let objcError = ArchObjCTryPerform({
            do {
                try action()
            } catch {
                swiftError = error
            }
        }) {
            throw objcError
        }
        if let swiftError {
            throw swiftError
        }
    }

    // MARK: - Text Substitution Compatibility (Smart Dashes / Smart Quotes)

    /// Disables macOS WebKit's automatic dash/quote/text substitutions at the `UserDefaults` level
    /// before the first `WKWebView` initializes WebKit's process-wide `TextCheckerState` (#6, #65).
    /// Without this, macOS `WKWebView` rewrites `--` to `—` (U+2014) and `"` to `”` (U+201D) even
    /// during programmatic `document.execCommand("insertText", ...)`, breaking GitHub's React
    /// Markdown uploader (`<!-- Uploading "image.png"... -->` -> `<!-- Uploading "image.png"... —>`).
    /// 左右の端の弾みを切り替える。弾みがあると、ページが使わなかった横スクロールが知らされない。
    /// 上下は変えない。非公開の仕組みが使えないときは `false`。
    internal static func setHorizontalRubberBanding(_ enabled: Bool, on webView: WKWebView) -> Bool {
        guard !isSafeModeActive else { return false }
        let getter = NSSelectorFromString("_rubberBandingEnabled")
        let setter = NSSelectorFromString("_setRubberBandingEnabled:")
        guard webView.responds(to: getter), webView.responds(to: setter),
              let method = class_getInstanceMethod(type(of: webView), setter),
              let getMethod = class_getInstanceMethod(type(of: webView), getter),
              let encoding = method_getTypeEncoding(method),
              String(cString: encoding).hasPrefix("v") else { return false }
        typealias Get = @convention(c) (AnyObject, Selector) -> UInt
        typealias Set = @convention(c) (AnyObject, Selector, UInt) -> Void
        return performSafely("rubberBanding") {
            let current = unsafeBitCast(method_getImplementation(getMethod), to: Get.self)(webView, getter)
            // `_WKRectEdge`: 左 1、上 2、右 4、下 8。
            let next = enabled ? current | 5 : current & ~5
            if next != current {
                unsafeBitCast(method_getImplementation(method), to: Set.self)(webView, setter, next)
            }
        }
    }

    public static func registerDefaultTextSubstitutionPreferences() {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "WebAutomaticDashSubstitutionEnabled")
        defaults.set(false, forKey: "WebAutomaticQuoteSubstitutionEnabled")
        defaults.set(false, forKey: "WebAutomaticTextReplacementEnabled")
    }

    /// Disables automatic dash, quote, and text substitutions on a live `WKWebView` instance (#6, #65).
    /// Necessary in addition to `registerDefaultTextSubstitutionPreferences()` because WebKit caches
    /// `TextCheckerState` per `WebPageProxy` once any `WKWebView` has been created in the process.
    public static func disableAutomaticTextSubstitutions(on webView: WKWebView) {
        registerDefaultTextSubstitutionPreferences()
        guard !isSafeModeActive else { return }
        setBool(false, on: webView, selectorName: "setAutomaticDashSubstitutionEnabled:")
        setBool(false, on: webView, selectorName: "setAutomaticQuoteSubstitutionEnabled:")
        setBool(false, on: webView, selectorName: "setAutomaticTextReplacementEnabled:")
    }

    // MARK: - Apply Configuration & Live Preferences

    public static func applyConfiguration(
        _ config: WKWebViewConfiguration,
        settings: ExperimentalEngineSettings,
        isInitialLoadSettled: Bool = true
    ) {
        if !isSafeModeActive {
            // Enable the WebKit Navigation API (`window.navigation`) so web apps that require a
            // native `navigate` event guard inside sandboxed preview iframes (e.g. Muse HTML
            // previews, #4) work on macOS 15 WebKit where it defaults to false.
            setFeatureEnabled(true, key: "NavigationAPIEnabled", on: config.preferences)
            // macOS 15 WebKit では既定 false の DNS プリフェッチを有効化し、外部CDN等の初動名前解決を短縮する (#129)。
            setFeatureEnabled(true, key: "DNSPrefetchingEnabled", on: config.preferences)
        }
        if settings.masterSPIEnabled && !isSafeModeActive {
            applyPreferences(config.preferences, settings: settings, isInitialLoadSettled: isInitialLoadSettled)
        }
        // Apply public `inactiveSchedulingPolicy` LAST because toggling `_WKFeature`
        // (`ShouldTakeNearSuspendedAssertions`) resets `inactiveSchedulingPolicy` inside WebKit.
        applyEffectiveInactiveSchedulingPolicy(
            settings.inactiveSchedulingPolicy,
            isInitialLoadSettled: isInitialLoadSettled,
            to: config.preferences
        )
    }

    public static func applyLivePreferences(
        to webView: WKWebView,
        settings: ExperimentalEngineSettings,
        isInitialLoadSettled: Bool = true
    ) {
        guard settings.masterSPIEnabled, !isSafeModeActive else {
            // Ensure debug HUDs turn cleanly off when SPIs are disabled
            setBool(false, on: webView.configuration.preferences, selectorName: "_setResourceUsageOverlayVisible:")
            setBool(false, on: webView.configuration.preferences, selectorName: "_setCompositingBordersVisible:")
            setBool(false, on: webView.configuration.preferences, selectorName: "_setCompositingRepaintCountersVisible:")
            // Always resume paused animations so caret blink & spinners never get stuck frozen
            resumeAnimationsIfNeeded(for: webView)
            // Never leave a page stranded in suspended state if SPIs were turned off
            if let ctrl = suspendControllers.object(forKey: webView) {
                ctrl.pendingSuspendTask?.cancel()
                ctrl.pendingSuspendTask = nil
            }
            if isSuspendedOrSuspending(webView) {
                requestResume(for: webView)
            }
            applyEffectiveInactiveSchedulingPolicy(
                settings.inactiveSchedulingPolicy,
                isInitialLoadSettled: isInitialLoadSettled,
                to: webView.configuration.preferences
            )
            return
        }

        if !settings.enableBackgroundAnimationFreeze {
            resumeAnimationsIfNeeded(for: webView)
        }

        if !settings.enableDeepPageSuspend {
            if let ctrl = suspendControllers.object(forKey: webView) {
                ctrl.pendingSuspendTask?.cancel()
                ctrl.pendingSuspendTask = nil
            }
            if isSuspendedOrSuspending(webView) {
                requestResume(for: webView)
            }
        }

        applyPreferences(webView.configuration.preferences, settings: settings, isInitialLoadSettled: isInitialLoadSettled)
        // Re-apply public `inactiveSchedulingPolicy` after `_WKFeature` mutations.
        applyEffectiveInactiveSchedulingPolicy(
            settings.inactiveSchedulingPolicy,
            isInitialLoadSettled: isInitialLoadSettled,
            to: webView.configuration.preferences
        )
    }

    /// Prevents `.suspend` or `.throttle` from starving a brand-new WKWebView before its
    /// initial load and SPA hydration grace settle (e.g. cold-start Muse #70, #90, #99), then
    /// restores the user's configured policy afterwards.
    public static func applyEffectiveInactiveSchedulingPolicy(
        _ option: InactiveSchedulingPolicyOption,
        isInitialLoadSettled: Bool,
        to prefs: WKPreferences
    ) {
        let effective: InactiveSchedulingPolicyOption = isInitialLoadSettled ? option : .none
        applyInactiveSchedulingPolicy(effective, to: prefs)
    }

    private static func applyPreferences(
        _ prefs: WKPreferences,
        settings: ExperimentalEngineSettings,
        isInitialLoadSettled: Bool = true
    ) {
        // Hold off escalating DOM timer throttling and RunningBoard NearSuspended assertions
        // until the tab's initial load & SPA hydration grace settle so cold-start heavy SPAs
        // (e.g. Muse, #90, #99) never hit client-side JS/IndexedDB/WebSocket timeouts.
        let effectiveTimerThrottling = isInitialLoadSettled ? settings.enableEscalatingTimerThrottling : false
        setBool(effectiveTimerThrottling, on: prefs, selectorName: "_setHiddenPageDOMTimerThrottlingAutoIncreases:")
        setBool(!settings.disableAggressiveTileRetention, on: prefs, selectorName: "_setAggressiveTileRetentionEnabled:")

        // Live WebKit debug HUDs
        setBool(settings.showResourceUsageOverlay, on: prefs, selectorName: "_setResourceUsageOverlayVisible:")
        setBool(settings.showCompositingBorders, on: prefs, selectorName: "_setCompositingBordersVisible:")
        setBool(settings.showCompositingBorders, on: prefs, selectorName: "_setCompositingRepaintCountersVisible:")

        // _WKFeature toggles
        let effectiveNearSuspended = isInitialLoadSettled ? settings.enableNearSuspendedAssertions : false
        setFeatureEnabled(effectiveNearSuspended, key: "ShouldTakeNearSuspendedAssertions", on: prefs)
        setFeatureEnabled(settings.enableLowPowerWebGL, key: "ForceWebGLUsesLowPower", on: prefs)
        setFeatureEnabled(settings.prefer60FPS, key: "PreferPageRenderingUpdatesNear60FPSEnabled", on: prefs)
    }

    private static func applyInactiveSchedulingPolicy(_ option: InactiveSchedulingPolicyOption, to prefs: WKPreferences) {
        performSafely("setInactiveSchedulingPolicy") {
            switch option {
            case .none:
                prefs.inactiveSchedulingPolicy = .none
            case .throttle:
                prefs.inactiveSchedulingPolicy = .throttle
            case .suspend:
                prefs.inactiveSchedulingPolicy = .suspend
            }
        }
    }

    // MARK: - Background Tab Lifecycle (Serialized Animation Freeze & Deep Page Suspend)

    private static func controller(for webView: WKWebView) -> PageSuspendController {
        if let existing = suspendControllers.object(forKey: webView) {
            return existing
        }
        let created = PageSuspendController()
        created.isKnownSuspended = getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
        suspendControllers.setObject(created, forKey: webView)
        return created
    }

    /// Default grace delay before automatic background `_suspendPage:` runs, so brief tab
    /// switches and SPA post-shell hydration (fetch/WebSocket/GraphQL, e.g. Muse #64) can finish
    /// cleanly instead of getting frozen mid-load.
    public static let defaultDeepSuspendGraceDelay: Duration = .seconds(15)

    /// Cleans up any pending callbacks/waiters when a `ManagedWebTab` is unloaded.
    public static func unregister(_ webView: WKWebView) {
        if let ctrl = suspendControllers.object(forKey: webView) {
            ctrl.isTornDown = true
            ctrl.pendingSuspendTask?.cancel()
            ctrl.pendingSuspendTask = nil
            ctrl.orderedPendingActions.removeAll()
            ctrl.coalescedDeferredActions.removeAll()
            ctrl.coalescedOrder.removeAll()
            flushWaitersOnly(ctrl: ctrl)
            suspendControllers.removeObject(forKey: webView)
        }
    }

    private static func resumeAnimationsIfNeeded(for webView: WKWebView) {
        guard let ctrl = suspendControllers.object(forKey: webView), ctrl.animationsPaused else {
            return
        }
        ctrl.animationsPaused = false
        performOrDeferUntilResumed(webView, key: "animations") { [weak webView] in
            guard let webView else { return }
            callVoidCompletionSPI(on: webView, selectorName: "_playAllAnimationsWithCompletionHandler:")
        }
    }

    /// Unconditionally resumes WebKit animations (including text caret blink animations)
    /// when a WebView returns to the foreground, guarding against missed pause/play pairings (#91).
    public static func ensureAnimationsPlaying(for webView: WKWebView) {
        guard !isSafeModeActive else { return }
        if let ctrl = suspendControllers.object(forKey: webView) {
            ctrl.animationsPaused = false
        }
        performOrDeferUntilResumed(webView, key: "animations") { [weak webView] in
            guard let webView else { return }
            callVoidCompletionSPI(on: webView, selectorName: "_playAllAnimationsWithCompletionHandler:")
        }
    }

    public static func setBackgroundState(
        isBackground: Bool,
        for webView: WKWebView,
        settings: ExperimentalEngineSettings,
        isAudible: Bool = false,
        isInitialLoadSettled: Bool = true,
        deepSuspendGrace: Duration = defaultDeepSuspendGraceDelay
    ) {
        if !isBackground {
            if let ctrl = suspendControllers.object(forKey: webView) {
                ctrl.pendingSuspendTask?.cancel()
                ctrl.pendingSuspendTask = nil
            }
            // Always unfreeze animations if we previously paused them, even if the user
            // toggled `enableBackgroundAnimationFreeze` off in the meantime (prevents
            // permanent cursor blink / spinner freeze reported in #24).
            if let ctrl = suspendControllers.object(forKey: webView), ctrl.animationsPaused {
                resumeAnimationsIfNeeded(for: webView)
            } else if settings.masterSPIEnabled && !isSafeModeActive && settings.enableBackgroundAnimationFreeze {
                performOrDeferUntilResumed(webView, key: "animations") { [weak webView] in
                    guard let webView else { return }
                    callVoidCompletionSPI(on: webView, selectorName: "_playAllAnimationsWithCompletionHandler:")
                }
            }

            if isSuspendedOrSuspending(webView) {
                requestResume(for: webView)
            }
            return
        }

        if !settings.masterSPIEnabled || isSafeModeActive || !settings.enableDeepPageSuspend || isAudible {
            let ctrl = suspendControllers.object(forKey: webView)
            ctrl?.pendingSuspendTask?.cancel()
            ctrl?.pendingSuspendTask = nil
        }
        guard settings.masterSPIEnabled, !isSafeModeActive else { return }
        // Never freeze animations or deep-suspend a tab whose initial load is still in flight;
        // otherwise briefly switching tabs or apps while a heavy SPA boots halts its load.
        guard isInitialLoadSettled else { return }

        if settings.enableBackgroundAnimationFreeze, !isSuspendedOrSuspending(webView) {
            let ctrl = controller(for: webView)
            ctrl.animationsPaused = true
            callVoidCompletionSPI(on: webView, selectorName: "_pauseAllAnimationsWithCompletionHandler:")
        }

        if settings.enableDeepPageSuspend {
            // Skip suspending an audible tab (keeps BGM/YouTube alive). The caller passes
            // `isAudible` from BrowserStore's unified check, which includes the grace period
            // past the last observed sound; the instant `_isPlayingAudio` probe below stays
            // as a second line of defense for callers that cannot know the grace state.
            guard !isAudible && !getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false) else {
                return
            }
            let ctrl = controller(for: webView)
            guard !ctrl.isTornDown, !ctrl.isKnownSuspended, ctrl.desiredState != .suspended else {
                return
            }
            if deepSuspendGrace <= .zero {
                ctrl.pendingSuspendTask?.cancel()
                ctrl.pendingSuspendTask = nil
                ctrl.desiredState = .suspended
                driveTransition(for: webView)
            } else if ctrl.pendingSuspendTask == nil {
                ctrl.pendingSuspendTask = Task { @MainActor [weak webView] in
                    try? await Task.sleep(for: deepSuspendGrace)
                    guard !Task.isCancelled, let webView else { return }
                    guard let activeCtrl = suspendControllers.object(forKey: webView),
                          !activeCtrl.isTornDown else { return }
                    activeCtrl.pendingSuspendTask = nil
                    guard !isSafeModeActive,
                          !getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false) else {
                        return
                    }
                    activeCtrl.desiredState = .suspended
                    driveTransition(for: webView)
                }
            }
        }
    }

    public static func isPageSuspended(_ webView: WKWebView) -> Bool {
        if let ctrl = suspendControllers.object(forKey: webView), ctrl.isKnownSuspended {
            return true
        }
        return getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
    }

    /// True whenever the WebView is currently suspended, scheduled to suspend, or mid-transition.
    public static func isSuspendedOrSuspending(_ webView: WKWebView) -> Bool {
        if let ctrl = suspendControllers.object(forKey: webView) {
            if ctrl.isKnownSuspended || ctrl.isTransitioning || ctrl.desiredState == .suspended {
                return true
            }
        }
        return getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
    }

    /// Wakes `webView` if suspended (or mid-suspend) and executes `action` strictly after resume completes.
    /// When already active, executes `action` synchronously inside `performSafely`, automatically queueing
    /// a resume retry if WebKit reported a surprise suspended exception.
    public static func ensureResumed(
        _ webView: WKWebView,
        then action: @escaping @MainActor () -> Void
    ) {
        if !isSuspendedOrSuspending(webView) {
            let succeeded = performSafely("ensureResumed.fastPath") {
                action()
            }
            if succeeded {
                return
            }
            // WebKit threw an exception despite _isSuspended returning false — mark suspended & recover via resume
            let ctrl = controller(for: webView)
            ctrl.isKnownSuspended = true
        }

        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return }
        ctrl.pendingSuspendTask?.cancel()
        ctrl.pendingSuspendTask = nil
        ctrl.desiredState = .active
        ctrl.orderedPendingActions.append(action)
        driveTransition(for: webView)
    }

    /// Awaits until `webView` is fully resumed and out of any in-flight suspend/resume transition.
    public static func ensureResumedAsync(_ webView: WKWebView) async {
        guard isSuspendedOrSuspending(webView) else { return }
        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return }
        ctrl.pendingSuspendTask?.cancel()
        ctrl.pendingSuspendTask = nil
        ctrl.desiredState = .active
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            ctrl.resumeWaiters.append(cont)
            driveTransition(for: webView)
        }
    }

    /// Executes `action` immediately if `webView` is awake; if `webView` is suspended or suspending,
    /// coalesces the latest `action` under `key` WITHOUT waking the background tab and runs it automatically upon resume.
    public static func performOrDeferUntilResumed(
        _ webView: WKWebView,
        key: String,
        action: @escaping @MainActor () -> Void
    ) {
        if !isSuspendedOrSuspending(webView) {
            let succeeded = performSafely("performOrDefer:\(key)") {
                action()
            }
            if succeeded {
                return
            }
            let ctrl = controller(for: webView)
            ctrl.isKnownSuspended = true
        }

        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return }
        ctrl.enqueueCoalesced(key: key, action: action)
    }

    public static func suspendPage(_ webView: WKWebView) async -> Bool {
        guard !isSafeModeActive else { return false }
        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return false }

        while ctrl.isTransitioning && !ctrl.isTornDown {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                ctrl.transitionWaiters.append(cont)
            }
        }
        guard !ctrl.isTornDown else { return false }

        ctrl.pendingSuspendTask?.cancel()
        ctrl.pendingSuspendTask = nil
        ctrl.desiredState = .suspended
        if isPageSuspended(webView) {
            ctrl.isKnownSuspended = true
            return true
        }

        driveTransition(for: webView)
        while ctrl.isTransitioning && !ctrl.isTornDown {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                ctrl.transitionWaiters.append(cont)
            }
        }
        return ctrl.isKnownSuspended
    }

    public static func resumePage(_ webView: WKWebView) async -> Bool {
        await ensureResumedAsync(webView)
        return !isPageSuspended(webView)
    }

    private static func requestResume(for webView: WKWebView) {
        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return }
        ctrl.pendingSuspendTask?.cancel()
        ctrl.pendingSuspendTask = nil
        ctrl.desiredState = .active
        driveTransition(for: webView)
    }

    private static func driveTransition(for webView: WKWebView) {
        let ctrl = controller(for: webView)
        guard !ctrl.isTransitioning, !ctrl.isTornDown else { return }

        let rawSuspended = getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
        let currentlySuspended = ctrl.isKnownSuspended || rawSuspended

        if ctrl.desiredState == .active {
            if !currentlySuspended {
                ctrl.isKnownSuspended = false
                flushResumedState(ctrl: ctrl)
                return
            }

            ctrl.isTransitioning = true
            report(webView, "spiResumeStart", "wasKnownSuspended=\(ctrl.isKnownSuspended) raw=\(rawSuspended)")
            Task { @MainActor [weak webView] in
                guard let webView, !ctrl.isTornDown else {
                    ctrl.isTransitioning = false
                    notifyTransitionWaiters(ctrl: ctrl)
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                let ok: Bool
                if let override = boolCompletionOverrideForTesting {
                    ok = await override(webView, "_resumePage:")
                } else {
                    ok = await callBoolCompletionSPIAsync(on: webView, selectorName: "_resumePage:")
                }
                let rawAfter = getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
                // _resumePage: がタイムアウトまたは拒否された際、WebKit 側が非休眠（rawAfter == false）なら
                // isKnownSuspended を永続ロックせず解除して、タブ操作不能・再試行ループを防ぐ (#122)。
                let recoveredFromTimeout = !ok && !rawAfter
                ctrl.isKnownSuspended = rawAfter
                ctrl.isTransitioning = false
                report(webView, "spiResumeEnd", "ok=\(ok) rawAfter=\(rawAfter) isSuspended=\(ctrl.isKnownSuspended) recovered=\(recoveredFromTimeout)")
                notifyTransitionWaiters(ctrl: ctrl)

                guard !ctrl.isTornDown else {
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                if !ok {
                    // タイムアウト・失敗時は古いナビゲーション要求を再生しない。
                    ctrl.orderedPendingActions.removeAll()
                    if ctrl.isKnownSuspended {
                        flushWaitersOnly(ctrl: ctrl)
                        report(webView, "spiResumeFailed", "deferredActionsHeld rawAfter=true")
                        return
                    }
                    report(webView, "spiResumeFailed", "unlockedAfterTimeout rawAfter=false")
                    flushResumedState(ctrl: ctrl)
                    return
                }
                if ctrl.desiredState == .suspended {
                    driveTransition(for: webView)
                } else {
                    ctrl.isKnownSuspended = false
                    flushResumedState(ctrl: ctrl)
                }
            }
        } else {
            // desiredState == .suspended
            guard !isSafeModeActive else {
                ctrl.desiredState = .active
                ctrl.isKnownSuspended = false
                flushResumedState(ctrl: ctrl)
                return
            }

            if currentlySuspended {
                ctrl.isKnownSuspended = true
                return
            }

            if getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false) {
                ctrl.desiredState = .active
                flushResumedState(ctrl: ctrl)
                return
            }

            ctrl.isTransitioning = true
            report(webView, "spiSuspendStart", "raw=\(rawSuspended)")
            Task { @MainActor [weak webView] in
                guard let webView, !ctrl.isTornDown else {
                    ctrl.isTransitioning = false
                    notifyTransitionWaiters(ctrl: ctrl)
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                // 休眠中のページを全画面リサイズ時の描画同期に巻き込まない (#151)。
                // attachmentDeferred 中でも非表示タブの休眠前退避は常に実行する。
                if let host = webView.superview as? OpaqueWebHostNSView {
                    host.detachHiddenWebViewForSuspension(webView)
                }
                let ok = await callBoolCompletionSPIAsync(on: webView, selectorName: "_suspendPage:")
                let postSuspended = ok || getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
                ctrl.isKnownSuspended = postSuspended
                ctrl.isTransitioning = false
                report(webView, "spiSuspendEnd", "ok=\(ok) isSuspended=\(postSuspended) desired=\(ctrl.desiredState == .active ? "active" : "suspended")")
                notifyTransitionWaiters(ctrl: ctrl)

                guard !ctrl.isTornDown else {
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                if ctrl.desiredState == .active {
                    // Tab was re-selected while _suspendPage: was in flight — immediately resume cleanly.
                    driveTransition(for: webView)
                } else if !postSuspended {
                    // WebKit declined suspension (e.g., uncommitted provisional load); return to active cleanly.
                    ctrl.desiredState = .active
                    flushResumedState(ctrl: ctrl)
                }
            }
        }
    }

    private static func notifyTransitionWaiters(ctrl: PageSuspendController) {
        guard !ctrl.transitionWaiters.isEmpty else { return }
        let waiters = ctrl.transitionWaiters
        ctrl.transitionWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private static func flushWaitersOnly(ctrl: PageSuspendController) {
        let rWaiters = ctrl.resumeWaiters
        ctrl.resumeWaiters.removeAll()
        for waiter in rWaiters {
            waiter.resume()
        }
        notifyTransitionWaiters(ctrl: ctrl)
    }

    private static func flushResumedState(ctrl: PageSuspendController) {
        guard !ctrl.isTornDown else {
            flushWaitersOnly(ctrl: ctrl)
            return
        }

        let keys = ctrl.coalescedOrder
        let deferred = ctrl.coalescedDeferredActions
        ctrl.coalescedOrder.removeAll()
        ctrl.coalescedDeferredActions.removeAll()

        let pending = ctrl.orderedPendingActions
        ctrl.orderedPendingActions.removeAll()

        let waiters = ctrl.resumeWaiters
        ctrl.resumeWaiters.removeAll()

        for key in keys {
            if let action = deferred[key] {
                performSafely("flushDeferred:\(key)") {
                    action()
                }
            }
        }
        for action in pending {
            performSafely("flushPending") {
                action()
            }
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
