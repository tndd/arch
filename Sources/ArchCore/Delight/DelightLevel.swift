import Foundation

/// 操作したときの演出の強さ。
public enum DelightLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case subtle
    case full

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return L10n.tr("オフ")
        case .subtle: return L10n.tr("控えめ")
        case .full: return L10n.tr("ドパガキ")
        }
    }
}

/// たまにだけ出る色違いの波紋。
internal enum DelightRarity: Equatable, Sendable {
    case gold
    case rainbow

    /// およそ 50 回に 1 回。`roll` は 0 以上 1 未満。
    static func draw(_ roll: Double) -> DelightRarity? {
        switch roll {
        case ..<0.01: return .rainbow
        case ..<0.02: return .gold
        default: return nil
        }
    }
}

/// 続けて閉じた回数。間が空くと最初に戻る。
internal struct DelightCombo {
    static let window: Duration = .milliseconds(2500)
    static let maxStep = 9

    private var last: ContinuousClock.Instant?
    private var step = 0

    /// 今回が何段目か（最初は 0）。
    mutating func hit(at now: ContinuousClock.Instant) -> Int {
        if let last, now - last <= Self.window {
            step = min(Self.maxStep, step + 1)
        } else {
            step = 0
        }
        last = now
        return step
    }

    mutating func reset() {
        last = nil
        step = 0
    }
}

/// 一括クリアで上から順に弾ける間隔。件数が多くても全体を長引かせない。
internal struct DelightSweep: Hashable, Sendable {
    let count: Int

    var interval: Double { min(0.055, 0.6 / Double(max(1, count))) }
    /// 締めの低音を鳴らす時刻。
    var thudTime: Double { Double(count) * interval + 0.06 }
}
