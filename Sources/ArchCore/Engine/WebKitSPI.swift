import AppKit
import ArchObjCBridge
import Foundation
import ObjectiveC.runtime
@preconcurrency import WebKit

// MARK: - Crash-Loop Safe Mode Watchdog

/// Tracks incomplete startups so that if a future macOS update changes a Private SPI ABI
/// and causes a boot crash, Arch automatically engages Safe Mode on the 3rd launch
/// (or immediately whenever the user holds the Option key / passes `--safe-mode`).
@MainActor
public final class SPISafeModeGuard {
    public struct SentinelState: Codable, Sendable {
        public var consecutiveIncompleteLaunches: Int
        public var lastLaunchAt: Date
        public var lastStableAt: Date?

        public init(
            consecutiveIncompleteLaunches: Int = 0,
            lastLaunchAt: Date = Date(),
            lastStableAt: Date? = nil
        ) {
            self.consecutiveIncompleteLaunches = consecutiveIncompleteLaunches
            self.lastLaunchAt = lastLaunchAt
            self.lastStableAt = lastStableAt
        }
    }

    public static let shared = SPISafeModeGuard()

    public private(set) var isSafeModeActive: Bool = false
    public private(set) var safeModeReason: String?
    public private(set) var incompleteLaunchCount: Int = 0

    private var sentinelURL: URL?
    private var stabilityTask: Task<Void, Never>?

    private init() {}

    /// Evaluates Safe Mode state before any Private SPI is invoked.
    /// Automatically disarms the incomplete-launch counter after `stabilityDelaySeconds` of healthy uptime.
    public func beginLaunchSession(
        sentinelURL: URL,
        forceSafeMode: Bool = false,
        stabilityDelaySeconds: Double = 6.0,
        crashThreshold: Int = 2
    ) {
        self.sentinelURL = sentinelURL
        stabilityTask?.cancel()
        stabilityTask = nil

        let previous = loadSentinel(from: sentinelURL) ?? SentinelState()
        let nextIncomplete = previous.consecutiveIncompleteLaunches + 1
        self.incompleteLaunchCount = previous.consecutiveIncompleteLaunches

        if forceSafeMode {
            isSafeModeActive = true
            safeModeReason = "Safe Mode requested manually (Option key or --safe-mode)"
            return
        }

        if previous.consecutiveIncompleteLaunches >= crashThreshold {
            isSafeModeActive = true
            safeModeReason = "Auto-engaged after \(previous.consecutiveIncompleteLaunches) consecutive incomplete launches"
            return
        }

        isSafeModeActive = false
        safeModeReason = nil

        let updated = SentinelState(
            consecutiveIncompleteLaunches: nextIncomplete,
            lastLaunchAt: Date(),
            lastStableAt: previous.lastStableAt
        )
        saveSentinel(updated, to: sentinelURL)

        if stabilityDelaySeconds > 0 {
            stabilityTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(stabilityDelaySeconds))
                guard !Task.isCancelled else { return }
                self?.markLaunchStable()
            }
        }
    }

    /// Marks the current launch healthy and clears the crash counter.
    public func markLaunchStable() {
        stabilityTask?.cancel()
        stabilityTask = nil
        incompleteLaunchCount = 0
        guard let sentinelURL else { return }
        let clean = SentinelState(
            consecutiveIncompleteLaunches: 0,
            lastLaunchAt: Date(),
            lastStableAt: Date()
        )
        saveSentinel(clean, to: sentinelURL)
    }

    /// Manually resets Safe Mode so Private SPIs can be re-enabled from Settings.
    public func resetSafeMode() {
        isSafeModeActive = false
        safeModeReason = nil
        markLaunchStable()
    }

    private func loadSentinel(from url: URL) -> SentinelState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SentinelState.self, from: data)
    }

    private func saveSentinel(_ state: SentinelState, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Diagnostics & Probe Models

public struct SPIProbeEntry: Identifiable, Sendable {
    public let id: String
    public let targetClass: String
    public let symbol: String
    public let category: String
    public let isAvailable: Bool
    public let typeEncoding: String
    public let note: String

    public init(
        targetClass: String,
        symbol: String,
        category: String,
        isAvailable: Bool,
        typeEncoding: String,
        note: String
    ) {
        self.id = "\(targetClass).\(symbol)"
        self.targetClass = targetClass
        self.symbol = symbol
        self.category = category
        self.isAvailable = isAvailable
        self.typeEncoding = typeEncoding
        self.note = note
    }
}

public struct WebKitTabDiagnostics: Equatable, Sendable {
    public let webProcessPID: Int32
    public let gpuProcessPID: Int32
    public let isSuspended: Bool
    public let isPlayingAudio: Bool
    public let hasSleepDisabler: Bool
    public let webProcessState: Int
    public let layerUpdateCount: UInt

    public var processStateLabel: String {
        switch webProcessState {
        case 0: return "Suspended"
        case 1: return "Background"
        case 2: return "Foreground"
        default: return "State(\(webProcessState))"
        }
    }
}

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

@MainActor
private final class OneShotBoolContinuation {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Bool) {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: value)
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
    private static var cachedFeaturesByKey: [String: NSObject]?
    /// Weak-keyed per-WKWebView serialized state controllers preventing `_suspendPage:` / `_resumePage:` races
    /// and deferring/queuing WKWebView operations that would otherwise trigger `THROW_IF_SUSPENDED`.
    private static let suspendControllers = NSMapTable<WKWebView, PageSuspendController>.weakToStrongObjects()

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

    // MARK: - Apply Configuration & Live Preferences

    public static func applyConfiguration(
        _ config: WKWebViewConfiguration,
        settings: ExperimentalEngineSettings
    ) {
        if settings.masterSPIEnabled && !isSafeModeActive {
            applyPreferences(config.preferences, settings: settings)
        }
        // Apply public `inactiveSchedulingPolicy` LAST because toggling `_WKFeature`
        // (`ShouldTakeNearSuspendedAssertions`) resets `inactiveSchedulingPolicy` inside WebKit.
        applyInactiveSchedulingPolicy(settings.inactiveSchedulingPolicy, to: config.preferences)
    }

    public static func applyLivePreferences(
        to webView: WKWebView,
        settings: ExperimentalEngineSettings
    ) {
        guard settings.masterSPIEnabled, !isSafeModeActive else {
            // Ensure debug HUDs turn cleanly off when SPIs are disabled
            setBool(false, on: webView.configuration.preferences, selectorName: "_setResourceUsageOverlayVisible:")
            setBool(false, on: webView.configuration.preferences, selectorName: "_setCompositingBordersVisible:")
            setBool(false, on: webView.configuration.preferences, selectorName: "_setCompositingRepaintCountersVisible:")
            // Always resume paused animations so caret blink & spinners never get stuck frozen
            resumeAnimationsIfNeeded(for: webView)
            // Never leave a page stranded in suspended state if SPIs were turned off
            if isSuspendedOrSuspending(webView) {
                requestResume(for: webView)
            }
            applyInactiveSchedulingPolicy(settings.inactiveSchedulingPolicy, to: webView.configuration.preferences)
            return
        }

        if !settings.enableBackgroundAnimationFreeze {
            resumeAnimationsIfNeeded(for: webView)
        }

        if !settings.enableDeepPageSuspend, isSuspendedOrSuspending(webView) {
            requestResume(for: webView)
        }

        applyPreferences(webView.configuration.preferences, settings: settings)
        // Re-apply public `inactiveSchedulingPolicy` after `_WKFeature` mutations.
        applyInactiveSchedulingPolicy(settings.inactiveSchedulingPolicy, to: webView.configuration.preferences)
    }

    private static func applyPreferences(_ prefs: WKPreferences, settings: ExperimentalEngineSettings) {
        setBool(settings.enableEscalatingTimerThrottling, on: prefs, selectorName: "_setHiddenPageDOMTimerThrottlingAutoIncreases:")
        setBool(!settings.disableAggressiveTileRetention, on: prefs, selectorName: "_setAggressiveTileRetentionEnabled:")

        // Live WebKit debug HUDs
        setBool(settings.showResourceUsageOverlay, on: prefs, selectorName: "_setResourceUsageOverlayVisible:")
        setBool(settings.showCompositingBorders, on: prefs, selectorName: "_setCompositingBordersVisible:")
        setBool(settings.showCompositingBorders, on: prefs, selectorName: "_setCompositingRepaintCountersVisible:")

        // _WKFeature toggles
        setFeatureEnabled(settings.enableNearSuspendedAssertions, key: "ShouldTakeNearSuspendedAssertions", on: prefs)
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

    /// Cleans up any pending callbacks/waiters when a `ManagedWebTab` is unloaded.
    public static func unregister(_ webView: WKWebView) {
        if let ctrl = suspendControllers.object(forKey: webView) {
            ctrl.isTornDown = true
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

    public static func setBackgroundState(
        isBackground: Bool,
        for webView: WKWebView,
        settings: ExperimentalEngineSettings,
        isAudible: Bool = false
    ) {
        if !isBackground {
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

        guard settings.masterSPIEnabled, !isSafeModeActive else { return }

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
            if !isAudible && !getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false) {
                let ctrl = controller(for: webView)
                ctrl.desiredState = .suspended
                driveTransition(for: webView)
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
        ctrl.desiredState = .active
        ctrl.orderedPendingActions.append(action)
        driveTransition(for: webView)
    }

    /// Awaits until `webView` is fully resumed and out of any in-flight suspend/resume transition.
    public static func ensureResumedAsync(_ webView: WKWebView) async {
        guard isSuspendedOrSuspending(webView) else { return }
        let ctrl = controller(for: webView)
        guard !ctrl.isTornDown else { return }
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
            Task { @MainActor [weak webView] in
                guard let webView, !ctrl.isTornDown else {
                    ctrl.isTransitioning = false
                    notifyTransitionWaiters(ctrl: ctrl)
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                _ = await callBoolCompletionSPIAsync(on: webView, selectorName: "_resumePage:")
                ctrl.isKnownSuspended = getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
                ctrl.isTransitioning = false
                notifyTransitionWaiters(ctrl: ctrl)

                guard !ctrl.isTornDown else {
                    flushWaitersOnly(ctrl: ctrl)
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
            Task { @MainActor [weak webView] in
                guard let webView, !ctrl.isTornDown else {
                    ctrl.isTransitioning = false
                    notifyTransitionWaiters(ctrl: ctrl)
                    flushWaitersOnly(ctrl: ctrl)
                    return
                }

                let ok = await callBoolCompletionSPIAsync(on: webView, selectorName: "_suspendPage:")
                let postSuspended = ok || getBool(on: webView, selectorName: "_isSuspended", defaultValue: false)
                ctrl.isKnownSuspended = postSuspended
                ctrl.isTransitioning = false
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

    // MARK: - Live Process & Tab Diagnostics

    public static func inspectTab(_ webView: WKWebView) -> WebKitTabDiagnostics {
        WebKitTabDiagnostics(
            webProcessPID: getInt32(on: webView, selectorName: "_webProcessIdentifier", defaultValue: 0),
            gpuProcessPID: getInt32(on: webView, selectorName: "_gpuProcessIdentifier", defaultValue: 0),
            isSuspended: isPageSuspended(webView),
            isPlayingAudio: getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false),
            hasSleepDisabler: getBool(on: webView, selectorName: "_hasSleepDisabler", defaultValue: false),
            webProcessState: getInt(on: webView, selectorName: "_webProcessState", defaultValue: -1),
            layerUpdateCount: getUInt(on: webView, selectorName: "_countOfUpdatesWithLayerChanges", defaultValue: 0)
        )
    }

    // MARK: - Runtime SPI Capability Probe

    public static func probeAllCapabilities() -> [SPIProbeEntry] {
        var entries: [SPIProbeEntry] = []

        func probeMethod(_ cls: AnyClass, _ name: String, category: String, note: String) {
            let sel = NSSelectorFromString(name)
            let method = class_getInstanceMethod(cls, sel)
            let enc = method.flatMap { method_getTypeEncoding($0) }.map { String(cString: $0) } ?? "missing"
            entries.append(SPIProbeEntry(
                targetClass: NSStringFromClass(cls),
                symbol: name,
                category: category,
                isAvailable: method != nil,
                typeEncoding: enc,
                note: note
            ))
        }

        func probeFeature(_ key: String, category: String, note: String) {
            let feature = featureObject(forKey: key)
            let defVal = feature?.value(forKey: "defaultValue")
            let enc = feature != nil ? "_WKFeature(default=\(defVal ?? "?"))" : "missing"
            entries.append(SPIProbeEntry(
                targetClass: "_WKFeature",
                symbol: key,
                category: category,
                isAvailable: feature != nil,
                typeEncoding: enc,
                note: note
            ))
        }

        // Power & Throttling SPIs
        probeMethod(WKPreferences.self, "_setHiddenPageDOMTimerThrottlingAutoIncreases:", category: "Power", note: "Escalating hidden DOM timer throttle")
        probeMethod(WKPreferences.self, "setInactiveSchedulingPolicy:", category: "Power", note: "Public macOS 14+ inactive tab policy")
        probeMethod(WKPreferences.self, "_setAggressiveTileRetentionEnabled:", category: "Memory", note: "Control offscreen CA tile VRAM retention")
        probeMethod(WKWebView.self, "_pauseAllAnimationsWithCompletionHandler:", category: "Power", note: "Freeze CSS/Web animations in background")
        probeMethod(WKWebView.self, "_playAllAnimationsWithCompletionHandler:", category: "Power", note: "Resume CSS/Web animations in foreground")
        probeMethod(WKWebView.self, "_suspendPage:", category: "Deep Freeze", note: "BFCache-style WebPage suspend")
        probeMethod(WKWebView.self, "_resumePage:", category: "Deep Freeze", note: "Instant WebPage resume")

        // _WKFeature flags
        probeFeature("ShouldTakeNearSuspendedAssertions", category: "Power", note: "RunningBoard NearSuspended assertion")
        probeFeature("ForceWebGLUsesLowPower", category: "GPU", note: "Force low-power GPU for WebGL")
        probeFeature("PreferPageRenderingUpdatesNear60FPSEnabled", category: "Display", note: "60fps cap vs ProMotion 120Hz")

        // Debug HUDs & Telemetry
        probeMethod(WKPreferences.self, "_setResourceUsageOverlayVisible:", category: "HUD", note: "WebKit live CPU/RAM/FPS overlay")
        probeMethod(WKPreferences.self, "_setCompositingBordersVisible:", category: "HUD", note: "CoreAnimation compositing borders")
        probeMethod(WKPreferences.self, "_setCompositingRepaintCountersVisible:", category: "HUD", note: "Live tile repaint counters")
        probeMethod(WKWebView.self, "_webProcessIdentifier", category: "Diag", note: "WebContent process PID")
        probeMethod(WKWebView.self, "_gpuProcessIdentifier", category: "Diag", note: "GPU process PID")
        probeMethod(WKWebView.self, "_isSuspended", category: "Diag", note: "WebPage suspend state")
        probeMethod(WKWebView.self, "_hasSleepDisabler", category: "Diag", note: "Active idle-sleep blocker check")
        probeMethod(WKWebView.self, "_countOfUpdatesWithLayerChanges", category: "Diag", note: "Layer tree commit counter")

        return entries
    }

    // MARK: - Safe ABI-Checked ObjC Dispatch Helpers

    private static func featureObject(forKey key: String) -> NSObject? {
        if cachedFeaturesByKey == nil {
            var map: [String: NSObject] = [:]
            let cls: AnyObject = WKPreferences.self
            let sel = NSSelectorFromString("_features")
            performSafely("_features") {
                if cls.responds(to: sel),
                   let list = cls.perform(sel)?.takeUnretainedValue() as? [NSObject] {
                    for item in list {
                        if let k = item.value(forKey: "key") as? String {
                            map[k] = item
                        }
                    }
                }
            }
            cachedFeaturesByKey = map
        }
        return cachedFeaturesByKey?[key]
    }

    private static func setFeatureEnabled(_ enabled: Bool, key: String, on prefs: WKPreferences) {
        guard let feature = featureObject(forKey: key) else { return }
        let sel = NSSelectorFromString("_setEnabled:forFeature:")
        guard prefs.responds(to: sel),
              let method = class_getInstanceMethod(type(of: prefs), sel),
              let encPtr = method_getTypeEncoding(method) else { return }
        let enc = String(cString: encPtr)
        // Expected: v28@0:8B16@20 (void return, BOOL + id arguments)
        guard enc.hasPrefix("v"), enc.contains("B"), enc.contains("@") else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        performSafely("_setEnabled:forFeature:") {
            imp(prefs, sel, enabled, feature)
        }
    }

    private static func setBool(_ value: Bool, on target: NSObject, selectorName: String) {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return }
        let enc = String(cString: encPtr)
        // Expected: v20@0:8B16 or v20@0:8c16
        guard enc.hasPrefix("v"), (enc.contains("B") || enc.contains("c")) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        performSafely(selectorName) {
            imp(target, sel, value)
        }
    }

    private static func getBool(on target: NSObject, selectorName: String, defaultValue: Bool) -> Bool {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return defaultValue }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("B") || enc.hasPrefix("c") else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getInt32(on target: NSObject, selectorName: String, defaultValue: Int32) -> Int32 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return defaultValue }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("i") else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int32
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getInt(on target: NSObject, selectorName: String, defaultValue: Int) -> Int {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return defaultValue }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("q") else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getUInt(on target: NSObject, selectorName: String, defaultValue: UInt) -> UInt {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return defaultValue }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("Q") else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> UInt
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    nonisolated private static func makeNoopObjCBlock() -> @convention(block) () -> Void {
        {}
    }

    nonisolated private static func makeBoolObjCBlock(
        _ handler: @escaping @Sendable (Bool) -> Void
    ) -> @convention(block) (Bool) -> Void {
        { ok in handler(ok) }
    }

    private static func callVoidCompletionSPI(on target: NSObject, selectorName: String) {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("v"), enc.contains("@?") else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block = makeNoopObjCBlock()
        let blockObj = unsafeBitCast(block, to: AnyObject.self)
        withExtendedLifetime(block) {
            _ = performSafely(selectorName) {
                imp(target, sel, blockObj)
            }
        }
    }

    private static func callBoolCompletionSPIAsync(
        on target: NSObject,
        selectorName: String,
        timeoutSeconds: Double = 2.0
    ) async -> Bool {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let method = class_getInstanceMethod(type(of: target), sel),
              let encPtr = method_getTypeEncoding(method) else { return false }
        let enc = String(cString: encPtr)
        guard enc.hasPrefix("v"), enc.contains("@?") else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)

        return await withCheckedContinuation { continuation in
            let box = OneShotBoolContinuation(continuation)
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                box.resume(returning: false)
            }

            let block = makeBoolObjCBlock { ok in
                Task { @MainActor in
                    timeoutTask.cancel()
                    box.resume(returning: ok)
                }
            }
            let blockObj = unsafeBitCast(block, to: AnyObject.self)
            let dispatched = withExtendedLifetime(block) {
                performSafely(selectorName) {
                    imp(target, sel, blockObj)
                }
            }
            if !dispatched {
                timeoutTask.cancel()
                box.resume(returning: false)
            }
        }
    }
}
