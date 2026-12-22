import AppKit
import ArchObjCBridge
import Foundation
import ObjectiveC.runtime
@preconcurrency import WebKit


extension WebKitSPI {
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
        probeFeature("NavigationAPIEnabled", category: "Compat", note: "Enable window.navigation API for sandboxed HTML previews (#4)")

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

    internal static func setFeatureEnabled(_ enabled: Bool, key: String, on prefs: WKPreferences) {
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

    internal static func setBool(_ value: Bool, on target: NSObject, selectorName: String) {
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

    internal static func getBool(on target: NSObject, selectorName: String, defaultValue: Bool) -> Bool {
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

    internal static func callVoidCompletionSPI(on target: NSObject, selectorName: String) {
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

    internal static func callBoolCompletionSPIAsync(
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
