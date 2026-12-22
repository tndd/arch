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
