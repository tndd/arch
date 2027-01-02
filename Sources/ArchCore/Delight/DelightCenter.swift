import Foundation
import Observation

/// 閉じた行の跡に重ねる演出 1 つ分。
internal struct DelightBurst: Identifiable {
    let id = UUID()
    let spaceID: UUID
    /// 一覧の中での行の位置。
    let rect: CGRect
    let step: Int
    let rarity: DelightRarity?
    let start: Date
    /// 弾けるまでの間、元の行の代わりに見せるタブ。
    var ghost: BrowserTab?

    static let duration = 0.6
    static let rareDuration = 1.0
    var duration: Double { rarity == nil ? Self.duration : Self.rareDuration }
}

/// 操作に合わせた演出・音・触覚をまとめて出す。操作そのものは待たせない。
@MainActor
@Observable
public final class DelightCenter {
    internal private(set) var bursts: [DelightBurst] = []

    @ObservationIgnored internal var output: (any DelightOutput)?
    @ObservationIgnored internal var roll: () -> Double = { .random(in: 0..<1) }
    @ObservationIgnored internal var now: () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored private var rowFrames: [UUID: CGRect] = [:]
    @ObservationIgnored private var combo = DelightCombo()
    @ObservationIgnored private var thudTask: Task<Void, Never>?
    @ObservationIgnored private let settings: @MainActor () -> (level: DelightLevel, sound: Bool)

    internal init(settings: @escaping @MainActor () -> (level: DelightLevel, sound: Bool)) {
        self.settings = settings
    }

    internal var level: DelightLevel { settings().level }

    /// 実際に音と触覚を出す。二度目からは何もしない。
    public func connectSystemOutput() {
        if output == nil { output = SystemDelightOutput() }
    }

    // MARK: - 行の位置

    internal func recordRowFrame(_ frame: CGRect, for tabID: UUID) { rowFrames[tabID] = frame }
    internal func forgetRow(_ tabID: UUID) { rowFrames[tabID] = nil }

    // MARK: - 操作

    /// タブを閉じた。`visibleIDs` は一覧に見えていた行。
    internal func tabsClosed(_ visibleIDs: [UUID], in spaceID: UUID) {
        guard level != .off else { return }
        let step = combo.hit(at: now())
        let rarity = DelightRarity.draw(roll())
        let start = Date()
        show(visibleIDs.compactMap { id in
            rowFrames[id].map {
                DelightBurst(spaceID: spaceID, rect: $0, step: step, rarity: rarity, start: start)
            }
        })
        play(.close(step: step))
        if rarity != nil { play(.sparkle) }
        output?.tap(.tick)
    }

    /// 一括クリア。上から順に弾け、最後に低音と触覚で締める。
    internal func cleared(_ tabs: [BrowserTab], in spaceID: UUID) {
        guard level != .off, !tabs.isEmpty else { return }
        combo.reset()
        let sweep = DelightSweep(count: tabs.count)
        let rarity = DelightRarity.draw(roll())
        let start = Date()
        show(tabs.enumerated().compactMap { index, tab in
            rowFrames[tab.id].map {
                DelightBurst(
                    spaceID: spaceID, rect: $0, step: min(index, DelightCombo.maxStep), rarity: rarity,
                    start: start.addingTimeInterval(Double(index) * sweep.interval), ghost: tab
                )
            }
        })
        play(.sweep(sweep))
        if rarity != nil { play(.sparkle) }
        output?.tap(.tick)
        thudTask?.cancel()
        thudTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sweep.thudTime))
            guard !Task.isCancelled else { return }
            self?.output?.tap(.thud)
        }
    }

    /// タブを押して離した。たまにだけ色違いの波紋を返す。
    internal func clicked() -> DelightRarity? {
        guard level != .off, let rarity = DelightRarity.draw(roll()) else { return nil }
        play(.sparkle)
        return rarity
    }

    /// 「元に戻す」で行が戻るときは、途中の演出を残さない。
    internal func cancel() {
        guard !bursts.isEmpty || thudTask != nil else { return }
        bursts.removeAll()
        thudTask?.cancel()
        thudTask = nil
        combo.reset()
        output?.stopSounds()
    }

    private func play(_ sound: DelightSound) {
        guard settings().sound else { return }
        output?.play(sound)
    }

    private func show(_ added: [DelightBurst]) {
        guard let end = added.map({ $0.start.addingTimeInterval($0.duration) }).max() else { return }
        bursts.append(contentsOf: added)
        let ids = Set(added.map(\.id))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            self?.bursts.removeAll { ids.contains($0.id) }
        }
    }
}
