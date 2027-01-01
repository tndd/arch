import Foundation
import Observation

/// タブの行やタイルを一度だけ光らせる合図。状態が変わるたびに番号を増やす。
@MainActor
@Observable
public final class TabPulses {
    public private(set) var tokens: [UUID: Int] = [:]
    /// いま光っているタブ。後から画面に入った行が、古い合図で光り直すのを防ぐ。
    public private(set) var activeIDs: Set<UUID> = []

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastPulseAt: [UUID: ContinuousClock.Instant] = [:]

    /// 転送など、続けて起きる変化は `coalesceInterval` で 1 回にまとめる。
    public func trigger(
        _ tabID: UUID,
        duration: Duration = .milliseconds(1050),
        coalesceInterval: Duration = .zero
    ) {
        let now = ContinuousClock.now
        if coalesceInterval > .zero, let last = lastPulseAt[tabID], now - last < coalesceInterval { return }
        lastPulseAt[tabID] = now
        tokens[tabID, default: 0] += 1
        activeIDs.insert(tabID)
        tasks[tabID]?.cancel()
        tasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.activeIDs.remove(tabID)
            self.tasks[tabID] = nil
        }
    }

    public func token(for tabID: UUID) -> Int { tokens[tabID] ?? 0 }

    public func isActive(_ tabID: UUID) -> Bool { activeIDs.contains(tabID) }

    internal func clear(_ tabID: UUID) {
        tasks.removeValue(forKey: tabID)?.cancel()
        activeIDs.remove(tabID)
        tokens.removeValue(forKey: tabID)
        lastPulseAt.removeValue(forKey: tabID)
    }
}
