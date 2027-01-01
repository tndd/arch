import Foundation
import IOKit.ps

/// Current macOS power source reported by IOKit Power Sources.
public enum PowerSource: String, Codable, Equatable, Sendable {
    case ac
    case battery

    public static func current() -> PowerSource {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let typeRef = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() else {
            return .ac
        }
        let typeString = typeRef as String
        return (typeString == kIOPSBatteryPowerValue) ? .battery : .ac
    }
}

/// Snapshot of macOS power & thermal conditions used to balance responsiveness on AC power
/// with aggressive power saving on battery, Low Power Mode, or elevated thermal pressure.
public struct SystemPowerProfile: Equatable, Sendable {
    public var powerSource: PowerSource
    public var isLowPowerMode: Bool
    public var thermalState: ProcessInfo.ThermalState

    public init(
        powerSource: PowerSource = .ac,
        isLowPowerMode: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal
    ) {
        self.powerSource = powerSource
        self.isLowPowerMode = isLowPowerMode
        self.thermalState = thermalState
    }

    public static func current() -> SystemPowerProfile {
        SystemPowerProfile(
            powerSource: PowerSource.current(),
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalState: ProcessInfo.processInfo.thermalState
        )
    }

    public var isUnderThermalPressure: Bool {
        thermalState == .serious || thermalState == .critical
    }

    public var isConstrainedPower: Bool {
        isLowPowerMode || isUnderThermalPressure
    }

    public var isBatteryOrConstrained: Bool {
        powerSource == .battery || isConstrainedPower
    }

    /// Human-readable Japanese status summary for Settings -> Power.
    public var localizedSummary: String {
        let sourceText = (powerSource == .battery) ? L10n.tr("バッテリー駆動") : L10n.tr("電源アダプタ接続")
        var flags: [String] = []
        if isLowPowerMode { flags.append(L10n.tr("低電力モード")) }
        switch thermalState {
        case .serious: flags.append(L10n.tr("本体温度上昇"))
        case .critical: flags.append(L10n.tr("高発熱"))
        default: break
        }
        if flags.isEmpty {
            return sourceText
        }
        return "\(sourceText)（\(flags.joined(separator: L10n.tr("・")))）"
    }

    /// Favorite prewarm count tuned by power state:
    /// - AC power (normal): full `base` (6) for Arc-like instant clicks
    /// - Battery (normal): capped at 2 to avoid spawning 6 heavy SPAs while unplugged
    /// - Low Power Mode or thermal pressure: 0 (load on click only)
    public func effectiveMaxAutoPrewarmFavoriteCount(base: Int) -> Int {
        if isConstrainedPower {
            return 0
        }
        if powerSource == .battery {
            return min(base, 2)
        }
        return base
    }

    /// Retained hidden WebView cap inside `OpaqueWebHostNSView`:
    /// - AC power (normal): full `base` (6) for zero-rebuild instant tab switches
    /// - Battery (normal): 4
    /// - Low Power Mode or thermal pressure: 2 (sheds offscreen CA tile VRAM)
    public func effectiveMaxRetainedHiddenWebViews(base: Int) -> Int {
        if isConstrainedPower {
            return min(base, 2)
        }
        if powerSource == .battery {
            return min(base, 4)
        }
        return base
    }

    /// Derives effective experimental SPI settings without overriding an explicit `masterSPIEnabled == false`
    /// or forcing Deep Page Suspend (which can disrupt background WebSockets).
    public func effectiveExperimentalSettings(from base: ExperimentalEngineSettings) -> ExperimentalEngineSettings {
        guard base.masterSPIEnabled else { return base }
        var effective = base
        if isBatteryOrConstrained {
            // Instant-resume optimizations with negligible UX cost:
            effective.enableBackgroundAnimationFreeze = true
            effective.disableAggressiveTileRetention = true
        }
        if isConstrainedPower {
            effective.enableNearSuspendedAssertions = true
        }
        return effective
    }
}

/// macOS カーネルから通知されるシステムメモリ圧迫レベル (#162)。
public enum SystemMemoryPressureLevel: String, Equatable, Sendable {
    case warning
    case critical
}

/// Event-driven (zero-polling) observer for macOS AC/battery switches, Low Power Mode,
/// thermal state changes, and system memory pressure events.
@MainActor
public final class SystemPowerMonitor {
    private let onChange: @MainActor (SystemPowerProfile) -> Void
    private let onMemoryPressure: (@MainActor (SystemMemoryPressureLevel) -> Void)?
    private var lastProfile: SystemPowerProfile
    nonisolated(unsafe) private var notificationObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var powerSourceRunLoopSource: CFRunLoopSource?
    nonisolated(unsafe) private var memoryPressureSource: DispatchSourceMemoryPressure?

    public init(
        onChange: @escaping @MainActor (SystemPowerProfile) -> Void,
        onMemoryPressure: (@MainActor (SystemMemoryPressureLevel) -> Void)? = nil
    ) {
        self.onChange = onChange
        self.onMemoryPressure = onMemoryPressure
        self.lastProfile = SystemPowerProfile.current()
        start()
    }

    deinit {
        stop()
    }

    private func start() {
        let center = NotificationCenter.default
        notificationObservers = [
            center.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            },
            center.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        ]

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let unmanagedSource = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<SystemPowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                monitor.refresh()
            }
        }, context) {
            let source = unmanagedSource.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = source
        }

        if onMemoryPressure != nil {
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.warning, .critical],
                queue: .main
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                let event = source.data
                let level: SystemMemoryPressureLevel = event.contains(.critical) ? .critical : .warning
                Task { @MainActor [weak self] in
                    self?.onMemoryPressure?(level)
                }
            }
            source.resume()
            memoryPressureSource = source
        }
    }

    nonisolated public func stop() {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
        if let source = memoryPressureSource {
            source.cancel()
            memoryPressureSource = nil
        }
    }

    public func refresh() {
        let current = SystemPowerProfile.current()
        guard current != lastProfile else { return }
        lastProfile = current
        onChange(current)
    }
}
