import AppKit
import ArchObjCBridge
import Foundation
import ObjectiveC.runtime
@preconcurrency import WebKit


extension WebKitSPI {
    // MARK: - Live Process & Tab Diagnostics

    /// Fast single-property audio check via `_isPlayingAudio` without probing all 7 diagnostic SPIs.
    public static func isPlayingAudio(_ webView: WKWebView) -> Bool {
        getBool(on: webView, selectorName: "_isPlayingAudio", defaultValue: false)
    }

    /// Reads whether page audio is currently muted via `_mediaMutedState` (`_WKMediaAudioMuted = 1`, #82).
    public static func isPageAudioMuted(_ webView: WKWebView) -> Bool {
        let mask = getUInt(on: webView, selectorName: "_mediaMutedState", defaultValue: 0)
        return (mask & 1) != 0
    }

    /// Mutes or unmutes all audio output (HTMLMediaElement, WebAudio, iframes) for `webView`
    /// via `_setPageMuted:` (`_WKMediaAudioMuted = 1`, #82). Returns true if the SPI ran cleanly.
    @discardableResult
    public static func setPageAudioMuted(_ muted: Bool, on webView: WKWebView) -> Bool {
        guard !isSafeModeActive else { return false }
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: webView,
            selectorName: "_setPageMuted:",
            kind: .setUInt,
            validateEncoding: { $0.hasPrefix("v") && $0.contains("Q") }
        ) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt) -> Void
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        let bitmask: UInt = muted ? 1 : 0
        return performSafely("_setPageMuted:") {
            imp(webView, sel, bitmask)
        }
    }

    /// Fast single-property sleep-disabler check via `_hasSleepDisabler` without probing all 7 diagnostic SPIs.
    public static func hasSleepDisabler(_ webView: WKWebView) -> Bool {
        getBool(on: webView, selectorName: "_hasSleepDisabler", defaultValue: false)
    }

    public static func inspectTab(_ webView: WKWebView) -> WebKitTabDiagnostics {
        WebKitTabDiagnostics(
            webProcessPID: getInt32(on: webView, selectorName: "_webProcessIdentifier", defaultValue: 0),
            gpuProcessPID: getInt32(on: webView, selectorName: "_gpuProcessIdentifier", defaultValue: 0),
            isSuspended: isPageSuspended(webView),
            isPlayingAudio: isPlayingAudio(webView),
            hasSleepDisabler: hasSleepDisabler(webView),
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
        probeFeature("NavigationAPIEnabled", category: "Compat", note: "Enable window.navigation API for sandboxed HTML previews (#4)")
        probeFeature("DNSPrefetchingEnabled", category: "Network", note: "Enable DNS prefetching for external CDN/link hosts (#129)")

        // Debug HUDs & Telemetry
        probeMethod(WKPreferences.self, "_setResourceUsageOverlayVisible:", category: "HUD", note: "WebKit live CPU/RAM/FPS overlay")
        probeMethod(WKPreferences.self, "_setCompositingBordersVisible:", category: "HUD", note: "CoreAnimation compositing borders")
        probeMethod(WKPreferences.self, "_setCompositingRepaintCountersVisible:", category: "HUD", note: "Live tile repaint counters")
        probeMethod(WKWebView.self, "_webProcessIdentifier", category: "Diag", note: "WebContent process PID")
        probeMethod(WKWebView.self, "_gpuProcessIdentifier", category: "Diag", note: "GPU process PID")
        probeMethod(WKWebView.self, "_isSuspended", category: "Diag", note: "WebPage suspend state")
        probeMethod(WKWebView.self, "_isPlayingAudio", category: "Diag", note: "Audio playback state check")
        probeMethod(WKWebView.self, "_mediaMutedState", category: "Power", note: "WebView page audio mute bitmask")
        probeMethod(WKWebView.self, "_setPageMuted:", category: "Power", note: "Mute/unmute page audio per tab")
        probeMethod(WKWebView.self, "_hasSleepDisabler", category: "Diag", note: "Active idle-sleep blocker check")
        probeMethod(WKWebView.self, "_countOfUpdatesWithLayerChanges", category: "Diag", note: "Layer tree commit counter")

        return entries
    }

    // MARK: - Safe ABI-Checked ObjC Dispatch Helpers (With Verified IMP Cache)

    @MainActor
    private enum VerifiedIMPCache {
        enum SignatureKind: Hashable {
            case setFeatureBool
            case setObject
            case setBool
            case setUInt
            case getBool
            case getInt32
            case getInt
            case getUInt
            case voidCompletion
        }

        struct Key: Hashable {
            let classID: ObjectIdentifier
            let selectorName: String
            let kind: SignatureKind
        }

        enum Entry {
            case resolved(Selector, IMP)
            case unavailable
        }

        static var entries: [Key: Entry] = [:]

        static func resolve(
            on target: NSObject,
            selectorName: String,
            kind: SignatureKind,
            validateEncoding: (String) -> Bool
        ) -> (Selector, IMP)? {
            let targetClass: AnyClass = type(of: target)
            let key = Key(classID: ObjectIdentifier(targetClass), selectorName: selectorName, kind: kind)
            if let cached = entries[key] {
                switch cached {
                case .resolved(let sel, let imp):
                    return (sel, imp)
                case .unavailable:
                    return nil
                }
            }

            let sel = NSSelectorFromString(selectorName)
            guard target.responds(to: sel),
                  let method = class_getInstanceMethod(targetClass, sel),
                  let encPtr = method_getTypeEncoding(method) else {
                entries[key] = .unavailable
                return nil
            }
            let enc = String(cString: encPtr)
            guard validateEncoding(enc) else {
                entries[key] = .unavailable
                return nil
            }
            let imp = method_getImplementation(method)
            entries[key] = .resolved(sel, imp)
            return (sel, imp)
        }
    }

    private static func resolveVerifiedIMP(
        on target: NSObject,
        selectorName: String,
        kind: VerifiedIMPCache.SignatureKind,
        validateEncoding: (String) -> Bool
    ) -> (Selector, IMP)? {
        VerifiedIMPCache.resolve(
            on: target,
            selectorName: selectorName,
            kind: kind,
            validateEncoding: validateEncoding
        )
    }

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

    internal static func setFeatureEnabled(_ enabled: Bool, key: String, on prefs: WKPreferences) {
        guard let feature = featureObject(forKey: key),
              let (sel, rawIMP) = resolveVerifiedIMP(
                  on: prefs,
                  selectorName: "_setEnabled:forFeature:",
                  kind: .setFeatureBool,
                  validateEncoding: { $0.hasPrefix("v") && $0.contains("B") && $0.contains("@") }
              ) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        performSafely("_setEnabled:forFeature:") {
            imp(prefs, sel, enabled, feature)
        }
    }

    @discardableResult
    internal static func setResourceObserver(_ observer: NSObject?, on view: WKWebView) -> Bool {
        let name = "_setResourceLoadDelegate:"
        guard let (sel, imp) = resolveVerifiedIMP(on: view, selectorName: name, kind: .setObject,
            validateEncoding: { $0.filter { !$0.isNumber } == "v@:@" }) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let setter = unsafeBitCast(imp, to: Setter.self)
        return performSafely(name) { setter(view, sel, observer) }
    }

    internal static func setBool(_ value: Bool, on target: NSObject, selectorName: String) {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .setBool,
            validateEncoding: { $0.hasPrefix("v") && ($0.contains("B") || $0.contains("c")) }
        ) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        performSafely(selectorName) {
            imp(target, sel, value)
        }
    }

    internal static func getBool(on target: NSObject, selectorName: String, defaultValue: Bool) -> Bool {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .getBool,
            validateEncoding: { $0.hasPrefix("B") || $0.hasPrefix("c") }
        ) else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getInt32(on target: NSObject, selectorName: String, defaultValue: Int32) -> Int32 {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .getInt32,
            validateEncoding: { $0.hasPrefix("i") }
        ) else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int32
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getInt(on target: NSObject, selectorName: String, defaultValue: Int) -> Int {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .getInt,
            validateEncoding: { $0.hasPrefix("q") }
        ) else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        var result = defaultValue
        performSafely(selectorName) {
            result = imp(target, sel)
        }
        return result
    }

    private static func getUInt(on target: NSObject, selectorName: String, defaultValue: UInt) -> UInt {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .getUInt,
            validateEncoding: { $0.hasPrefix("Q") }
        ) else { return defaultValue }
        typealias Fn = @convention(c) (AnyObject, Selector) -> UInt
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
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

    internal static func callVoidCompletionSPI(on target: NSObject, selectorName: String) {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .voidCompletion,
            validateEncoding: { $0.hasPrefix("v") && $0.contains("@?") }
        ) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let imp = unsafeBitCast(rawIMP, to: Fn.self)
        let block = makeNoopObjCBlock()
        let blockObj = unsafeBitCast(block, to: AnyObject.self)
        withExtendedLifetime(block) {
            _ = performSafely(selectorName) {
                imp(target, sel, blockObj)
            }
        }
    }

    internal static func callBoolCompletionSPIAsync(
        on target: NSObject,
        selectorName: String,
        timeoutSeconds: Double = 2.0
    ) async -> Bool {
        guard let (sel, rawIMP) = resolveVerifiedIMP(
            on: target,
            selectorName: selectorName,
            kind: .voidCompletion,
            validateEncoding: { $0.hasPrefix("v") && $0.contains("@?") }
        ) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let imp = unsafeBitCast(rawIMP, to: Fn.self)

        return await withCheckedContinuation { continuation in
            let box = OneShotBoolContinuation(continuation)
            let timeoutTask = Task.detached(priority: .utility) {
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
