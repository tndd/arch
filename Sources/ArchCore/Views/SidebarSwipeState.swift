import AppKit
import SwiftUI

/// 着地・取り消しの動き。臨界減衰のばねで、離した時の速さを引き継ぎ、行き過ぎずに止まる (#200)。
internal struct SidebarSwipeMotion {
    /// 止まる位置から見た開始位置（ページ幅 = 1）。
    let start: CGFloat
    let began: CFTimeInterval
    let duration: TimeInterval
    private let frequency: CGFloat
    private let velocity: CGFloat

    /// - Parameter velocity: 離した時の速さ（ページ幅/秒、右向きが正）。
    init(start: CGFloat, velocity: CGFloat, response: TimeInterval, began: CFTimeInterval = CACurrentMediaTime()) {
        self.start = start
        self.began = began
        let frequency = 2 * .pi / CGFloat(response)
        // 止まる位置へ向かう速さが固有の速さを超えると行き過ぎるので、そこで抑える。
        let limit = frequency * abs(start)
        let toward = min(limit, max(-limit / 2, start > 0 ? -velocity : velocity))
        self.frequency = frequency
        self.velocity = start > 0 ? -toward : toward
        var duration = 0.0
        while duration < 2, abs(Self.offset(start, self.velocity, frequency, duration)) > 0.0004 { duration += 1.0 / 120 }
        self.duration = duration
    }

    func offset(at time: CFTimeInterval) -> CGFloat {
        let elapsed = max(0, time - began)
        return elapsed >= duration ? 0 : Self.offset(start, velocity, frequency, elapsed)
    }

    private static func offset(_ start: CGFloat, _ velocity: CGFloat, _ frequency: CGFloat, _ time: TimeInterval) -> CGFloat {
        (start + (velocity + frequency * start) * CGFloat(time)) * exp(-frequency * CGFloat(time))
    }

    /// 同じ時刻から同じ曲線で動く Core Animation の動き。描画側で進むので、アプリが忙しくても止まらない。
    func animation(_ keyPath: String, from: Any, to: Any, on layer: CALayer) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.mass = 1
        spring.stiffness = frequency * frequency
        spring.damping = 2 * frequency
        spring.initialVelocity = start == 0 ? 0 : -velocity / start
        spring.fromValue = from
        spring.toValue = to
        spring.duration = duration
        spring.beginTime = layer.convertTime(began, from: nil)
        spring.fillMode = .both
        spring.isRemovedOnCompletion = false
        return spring
    }
}

/// スワイプと着地に合わせて動くビュー。位置は「選択中のページから見た指の移動量」（ページ幅 = 1、負＝次へ）。
@MainActor
internal protocol SidebarSwipeFollower: AnyObject {
    /// これから見せるスペースを用意する。動きの開始時刻を決める前に呼ぶ。
    func prepareSwipe(to spaceID: UUID)
    func followSwipe(progress: CGFloat, toward spaceID: UUID?)
    /// `spaceID` を選択中として、`motion` で定位置へ着地させる。
    func landSwipe(on spaceID: UUID, motion: SidebarSwipeMotion)
    /// 動きを終え、`spaceID` だけを定位置に見せる。
    func restSwipe(on spaceID: UUID)
}

/// 指の位置と着地の進み具合を、一覧・背景色・下部の表示へ同時に伝える。
/// 毎コマの値を SwiftUI に観測させず、直接レイヤーを動かす (#200)。
@Observable
@MainActor
internal final class SidebarSwipeState {
    @ObservationIgnored private let followers = NSHashTable<AnyObject>.weakObjects()
    @ObservationIgnored private(set) var activeID: UUID?
    @ObservationIgnored private var progress: CGFloat = 0
    @ObservationIgnored private var target: UUID?
    @ObservationIgnored private var motion: SidebarSwipeMotion?
    @ObservationIgnored private var generation = 0

    /// 今見えている位置。着地の途中でもう一度触れた時は、ここから動かす。
    var currentOffset: CGFloat {
        motion?.offset(at: CACurrentMediaTime()) ?? progress
    }

    var isMoving: Bool { motion != nil || progress != 0 }

    func add(_ follower: any SidebarSwipeFollower) {
        followers.add(follower)
    }

    func follow(progress newProgress: CGFloat, toward spaceID: UUID?) {
        generation += 1
        motion = nil
        if let spaceID, spaceID != target { each { $0.prepareSwipe(to: spaceID) } }
        target = spaceID
        progress = newProgress
        withoutImplicitActions { self.each { $0.followSwipe(progress: newProgress, toward: spaceID) } }
    }

    /// 隣（`direction` は次が `1`、前が `-1`）へ着地させる。切り替えの重い処理より先に呼ぶ。
    func land(on spaceID: UUID, direction: CGFloat, velocity: CGFloat = 0, response: TimeInterval = 0.22) {
        each { $0.prepareSwipe(to: spaceID) }
        let start = currentOffset + direction
        activeID = spaceID
        run(from: start, velocity: velocity, response: response)
    }

    /// クリックやショートカットでの切り替え。画面の入れ替えを先に反映してから動かし、最初のコマを落とさない。
    func slide(to spaceID: UUID, direction: CGFloat) {
        generation += 1
        let current = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current else { return }
            CATransaction.flush()
            self.land(on: spaceID, direction: direction, response: 0.30)
        }
    }

    func cancel(velocity: CGFloat = 0) {
        run(from: currentOffset, velocity: velocity, response: 0.22)
    }

    func rest(on spaceID: UUID) {
        generation += 1
        activeID = spaceID
        progress = 0
        motion = nil
        target = nil
        withoutImplicitActions { self.each { $0.restSwipe(on: spaceID) } }
    }

    private func run(from start: CGFloat, velocity: CGFloat, response: TimeInterval) {
        guard let activeID else { return }
        guard abs(start) > 0.001 else { return rest(on: activeID) }
        generation += 1
        let current = generation
        let motion = SidebarSwipeMotion(start: start, velocity: velocity, response: response)
        self.motion = motion
        progress = 0
        target = nil
        withoutImplicitActions { self.each { $0.landSwipe(on: activeID, motion: motion) } }
        // この後の切り替え処理を待たずに、描画側で動き始めさせる。
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration + 0.02) { [weak self] in
            guard let self, self.generation == current else { return }
            self.rest(on: activeID)
        }
    }

    private func each(_ body: (any SidebarSwipeFollower) -> Void) {
        for case let follower as any SidebarSwipeFollower in followers.allObjects { body(follower) }
    }

    private func withoutImplicitActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
