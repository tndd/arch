import Foundation

/// 閉じた行の跡に重ねる演出 1 つ分。
internal struct DelightBurst {
    let tabID: UUID
    let step: Int
    let rarity: DelightRarity?
    /// 操作から弾けるまでの秒数。
    var delay = 0.0
    /// 弾けるまでの間、元の行の代わりに見せるタブ。
    var ghost: BrowserTab?

    static let duration = 0.6
    static let rareDuration = 1.0
    var duration: Double { rarity == nil ? Self.duration : Self.rareDuration }
}

/// 演出を描く側。行の位置は、呼ばれたその時に自分で調べる。
@MainActor
internal protocol DelightStage: AnyObject {
    func show(_ bursts: [DelightBurst])
    func clear()
}

/// 操作に合わせた演出・音・触覚をまとめて出す。操作そのものは待たせない。
///
/// SwiftUI からは監視させない。演出のたびに一覧を作り直すと重くなる。
@MainActor
public final class DelightCenter {
    private let stages = NSHashTable<AnyObject>.weakObjects()

    internal var output: (any DelightOutput)?
    internal var roll: () -> Double = { .random(in: 0..<1) }
    internal var now: () -> ContinuousClock.Instant = { .now }
    private var combo = DelightCombo()
    private var thudTask: Task<Void, Never>?
    private let settings: @MainActor () -> (level: DelightLevel, sound: Bool)

    internal init(settings: @escaping @MainActor () -> (level: DelightLevel, sound: Bool)) {
        self.settings = settings
    }

    internal var level: DelightLevel { settings().level }

    /// 実際に音と触覚を出す。二度目からは何もしない。
    public func connectSystemOutput() {
        if output == nil { output = SystemDelightOutput() }
    }

    internal func addStage(_ stage: any DelightStage) { stages.add(stage) }

    // MARK: - 操作

    /// タブを閉じる。行が消える前に呼ぶ。
    internal func tabsClosed(_ tabIDs: [UUID]) {
        guard level != .off else { return }
        let step = combo.hit(at: now())
        let rarity = DelightRarity.draw(roll())
        show(tabIDs.map { DelightBurst(tabID: $0, step: step, rarity: rarity) })
        play(.close(step: step))
        if rarity != nil { play(.sparkle) }
        output?.tap(.tick)
    }

    /// 一括クリア。上から順に弾け、最後に低音と触覚で締める。行が消える前に呼ぶ。
    internal func cleared(_ tabs: [BrowserTab]) {
        guard level != .off, !tabs.isEmpty else { return }
        combo.reset()
        let sweep = DelightSweep(count: tabs.count)
        let rarity = DelightRarity.draw(roll())
        show(tabs.enumerated().map { index, tab in
            DelightBurst(
                tabID: tab.id, step: min(index, DelightCombo.maxStep), rarity: rarity,
                delay: Double(index) * sweep.interval, ghost: tab
            )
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
        forEachStage { $0.clear() }
        thudTask?.cancel()
        thudTask = nil
        combo.reset()
        output?.stopSounds()
    }

    private func play(_ sound: DelightSound) {
        guard settings().sound else { return }
        output?.play(sound)
    }

    private func show(_ bursts: [DelightBurst]) {
        guard !bursts.isEmpty else { return }
        forEachStage { $0.show(bursts) }
    }

    private func forEachStage(_ body: (any DelightStage) -> Void) {
        for case let stage as any DelightStage in stages.allObjects { body(stage) }
    }
}
