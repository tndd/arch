import Foundation
import Observation

/// タブの行やタイルを一度だけ光らせる合図。状態が変わるたびに番号を増やす。
@MainActor
public final class TabPulses {
    /// タブごとに分けて監視させ、1 つの合図でほかの行を計算し直させない。
    @MainActor
    @Observable
    fileprivate final class Entry {
        var token = 0
        /// いま光っているか。後から画面に入った行が、古い合図で光り直すのを防ぐ。
        var isActive = false
        @ObservationIgnored var task: Task<Void, Never>?
        @ObservationIgnored var lastPulseAt: ContinuousClock.Instant?
    }

    private var entries: [UUID: Entry] = [:]

    public var activeIDs: Set<UUID> { Set(entries.filter(\.value.isActive).keys) }

    private func entry(for tabID: UUID) -> Entry {
        if let entry = entries[tabID] { return entry }
        let entry = Entry()
        entries[tabID] = entry
        return entry
    }

    /// 転送など、続けて起きる変化は `coalesceInterval` で 1 回にまとめる。
    public func trigger(
        _ tabID: UUID,
        duration: Duration = .milliseconds(1050),
        coalesceInterval: Duration = .zero
    ) {
        let entry = entry(for: tabID)
        let now = ContinuousClock.now
        if coalesceInterval > .zero, let last = entry.lastPulseAt, now - last < coalesceInterval { return }
        entry.lastPulseAt = now
        entry.token += 1
        if !entry.isActive { entry.isActive = true }
        entry.task?.cancel()
        entry.task = Task { @MainActor [weak entry] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let entry else { return }
            entry.isActive = false
            entry.task = nil
        }
    }

    public func token(for tabID: UUID) -> Int { entry(for: tabID).token }

    public func isActive(_ tabID: UUID) -> Bool { entry(for: tabID).isActive }

    internal func clear(_ tabID: UUID) {
        guard let entry = entries.removeValue(forKey: tabID) else { return }
        entry.task?.cancel()
        entry.isActive = false
        entry.token = 0
    }
}
