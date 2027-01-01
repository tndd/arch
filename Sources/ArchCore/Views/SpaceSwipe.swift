// SpaceSwipe の判定と端の抵抗は Zigzag (https://github.com/ZigaoWang/zigzag) の
// `Zigzag/Sidebar/SidebarView.swift` から移植して改変した。
// Copyright 2026 Zigao Wang. Apache License 2.0（THIRD_PARTY_NOTICES.md）。

import Foundation

/// スペース間スワイプの規則。位置と速度は pt で、一覧が右へ動く（左のスペースが来る）向きが正。
enum SpaceSwipe {
    /// 横か縦かを決めるまでに指が動く距離。
    static let axisLock: CGFloat = 4
    /// この割合を超えて離すと隣のスペースに移る。
    static let landingShare: CGFloat = 0.35
    /// この速さ（pt/秒）以上のはじきは、短くても移る。
    static let flickSpeed: CGFloat = 300
    /// 離した時の速さに数える直近の時間。
    static let velocityWindow: TimeInterval = 0.08
    /// 端のスペースより先は、引くほど重くなり、幅のこの割合まで。
    static let edgeGive: CGFloat = 0.5
    private static let edgeStiffness: CGFloat = 0.55

    /// 行き先がない向きの引き具合（幅に対する割合）。
    static func rubberBand(_ travel: CGFloat) -> CGFloat {
        let pulled = (1 - 1 / (abs(travel) * edgeStiffness / edgeGive + 1)) * edgeGive
        return travel < 0 ? -pulled : pulled
    }

    /// 離した時にどちらへ移るか。-1 は左、1 は右、0 は元の位置。はじきは向きだけで決まる。
    static func landing(offset: CGFloat, velocity: CGFloat, width: CGFloat) -> Int {
        guard offset != 0 else { return 0 }
        if abs(velocity) >= flickSpeed {
            guard (velocity > 0) == (offset > 0) else { return 0 }
            return velocity > 0 ? -1 : 1
        }
        return abs(offset) >= width * landingShare ? (offset > 0 ? -1 : 1) : 0
    }

    static func velocity(_ samples: [(time: TimeInterval, dx: CGFloat)], at now: TimeInterval) -> CGFloat {
        let recent = samples.filter { now - $0.time <= velocityWindow }
        guard let first = recent.first, recent.count > 1, now > first.time else { return 0 }
        return recent.dropFirst().reduce(0) { $0 + $1.dx } / CGFloat(now - first.time)
    }
}
