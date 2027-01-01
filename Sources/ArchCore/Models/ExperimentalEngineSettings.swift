import Foundation

public enum InactiveSchedulingPolicyOption: Int, Codable, CaseIterable, Identifiable, Sendable {
    case suspend = 0
    case throttle = 1
    case none = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .suspend: return L10n.tr("サスペンド（最大省電力・SPA注意）")
        case .throttle: return L10n.tr("スロットル（推奨・バランス）")
        case .none: return L10n.tr("なし（フルスピード維持）")
        }
    }
}

/// Feature flags for isolated experimental WebKit Private SPI optimizations & debug HUDs.
/// Every toggle is guarded at runtime by `WebKitSPI` (`responds(to:)` + ABI check + Crash-Loop Safe Mode).
public struct ExperimentalEngineSettings: Codable, Equatable, Sendable {
    /// Master kill-switch for all Private SPI calls.
    public var masterSPIEnabled: Bool
    /// `_setHiddenPageDOMTimerThrottlingAutoIncreases:` (escalates background JS timer throttling over time).
    public var enableEscalatingTimerThrottling: Bool
    /// `WKPreferences.inactiveSchedulingPolicy` (0=None, 1=Throttle, 2=Suspend).
    public var inactiveSchedulingPolicy: InactiveSchedulingPolicyOption
    /// `_WKFeature`: `ShouldTakeNearSuspendedAssertions` (RunningBoard background process throttling).
    public var enableNearSuspendedAssertions: Bool
    /// `_WKFeature`: `ForceWebGLUsesLowPower` (forces low-power GPU path for WebGL).
    public var enableLowPowerWebGL: Bool
    /// `_setAggressiveTileRetentionEnabled:(false)` (reduces off-viewport tile VRAM retention).
    public var disableAggressiveTileRetention: Bool
    /// `_pauseAllAnimationsWithCompletionHandler:` / `_playAllAnimationsWithCompletionHandler:` on tab backgrounding.
    public var enableBackgroundAnimationFreeze: Bool
    /// Opt-in: `_suspendPage:` / `_resumePage:` BFCache-style deep page freeze when switching tabs.
    public var enableDeepPageSuspend: Bool
    /// `_WKFeature`: `PreferPageRenderingUpdatesNear60FPSEnabled` (true = 60fps power saving, false = 120Hz ProMotion).
    public var prefer60FPS: Bool
    /// `_setResourceUsageOverlayVisible:` (WebKit built-in live CPU/Memory/FPS HUD overlay).
    public var showResourceUsageOverlay: Bool
    /// `_setCompositingBordersVisible:` + `_setCompositingRepaintCountersVisible:` (CoreAnimation tile & repaint HUD).
    public var showCompositingBorders: Bool
    /// `WKWebView.isInspectable` (exposes WebViews in Safari's Develop menu for debugging DOM/Network/Console).
    public var enableWebInspector: Bool

    public init(
        masterSPIEnabled: Bool = true,
        enableEscalatingTimerThrottling: Bool = true,
        inactiveSchedulingPolicy: InactiveSchedulingPolicyOption = .throttle,
        enableNearSuspendedAssertions: Bool = false,
        enableLowPowerWebGL: Bool = true,
        disableAggressiveTileRetention: Bool = false,
        enableBackgroundAnimationFreeze: Bool = false,
        enableDeepPageSuspend: Bool = false,
        prefer60FPS: Bool = true,
        showResourceUsageOverlay: Bool = false,
        showCompositingBorders: Bool = false,
        enableWebInspector: Bool = false
    ) {
        self.masterSPIEnabled = masterSPIEnabled
        self.enableEscalatingTimerThrottling = enableEscalatingTimerThrottling
        self.inactiveSchedulingPolicy = inactiveSchedulingPolicy
        self.enableNearSuspendedAssertions = enableNearSuspendedAssertions
        self.enableLowPowerWebGL = enableLowPowerWebGL
        self.disableAggressiveTileRetention = disableAggressiveTileRetention
        self.enableBackgroundAnimationFreeze = enableBackgroundAnimationFreeze
        self.enableDeepPageSuspend = enableDeepPageSuspend
        self.prefer60FPS = prefer60FPS
        self.showResourceUsageOverlay = showResourceUsageOverlay
        self.showCompositingBorders = showCompositingBorders
        self.enableWebInspector = enableWebInspector
    }

    private enum CodingKeys: String, CodingKey {
        case masterSPIEnabled, enableEscalatingTimerThrottling, inactiveSchedulingPolicy
        case enableNearSuspendedAssertions, enableLowPowerWebGL, disableAggressiveTileRetention
        case enableBackgroundAnimationFreeze, enableDeepPageSuspend, prefer60FPS
        case showResourceUsageOverlay, showCompositingBorders, enableWebInspector
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing the
    /// whole state decode. This is the struct whose synthesized decoder caused
    /// Issue #38: dropping `enableInvisibleAutoplayBlock` made every state.json
    /// written by the new build unreadable to the old build (and any future field
    /// removal would have done the same in the other direction).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ExperimentalEngineSettings()
        masterSPIEnabled = try c.decodeIfPresent(Bool.self, forKey: .masterSPIEnabled) ?? defaults.masterSPIEnabled
        enableEscalatingTimerThrottling = try c.decodeIfPresent(Bool.self, forKey: .enableEscalatingTimerThrottling) ?? defaults.enableEscalatingTimerThrottling
        inactiveSchedulingPolicy = try c.decodeIfPresent(InactiveSchedulingPolicyOption.self, forKey: .inactiveSchedulingPolicy) ?? defaults.inactiveSchedulingPolicy
        enableNearSuspendedAssertions = try c.decodeIfPresent(Bool.self, forKey: .enableNearSuspendedAssertions) ?? defaults.enableNearSuspendedAssertions
        enableLowPowerWebGL = try c.decodeIfPresent(Bool.self, forKey: .enableLowPowerWebGL) ?? defaults.enableLowPowerWebGL
        disableAggressiveTileRetention = try c.decodeIfPresent(Bool.self, forKey: .disableAggressiveTileRetention) ?? defaults.disableAggressiveTileRetention
        enableBackgroundAnimationFreeze = try c.decodeIfPresent(Bool.self, forKey: .enableBackgroundAnimationFreeze) ?? defaults.enableBackgroundAnimationFreeze
        enableDeepPageSuspend = try c.decodeIfPresent(Bool.self, forKey: .enableDeepPageSuspend) ?? defaults.enableDeepPageSuspend
        prefer60FPS = try c.decodeIfPresent(Bool.self, forKey: .prefer60FPS) ?? defaults.prefer60FPS
        showResourceUsageOverlay = try c.decodeIfPresent(Bool.self, forKey: .showResourceUsageOverlay) ?? defaults.showResourceUsageOverlay
        showCompositingBorders = try c.decodeIfPresent(Bool.self, forKey: .showCompositingBorders) ?? defaults.showCompositingBorders
        enableWebInspector = try c.decodeIfPresent(Bool.self, forKey: .enableWebInspector) ?? defaults.enableWebInspector
    }
}
