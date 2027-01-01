import Foundation

/// 保存のまとめ書き。変更が続いても `maximumDelay` を超えて先送りしない。
/// 題名を毎秒変えるページがあると、単純な遅延では保存が永久に始まらない。
internal struct SaveDebouncer {
    let quietDelay: TimeInterval
    let maximumDelay: TimeInterval
    private var firstRequest: Date?
    private var lastRequest: Date?

    init(quietDelay: TimeInterval, maximumDelay: TimeInterval = 10) {
        self.quietDelay = quietDelay
        self.maximumDelay = maximumDelay
    }

    /// 新しい変更を受け、いまから何秒後に書くかを返す。
    mutating func delay(now: Date = Date()) -> TimeInterval {
        // 前の予約がもう書き終わっているなら、数え直す。
        if let lastRequest, now.timeIntervalSince(lastRequest) >= quietDelay { firstRequest = nil }
        lastRequest = now
        let first = firstRequest ?? now
        let remaining = maximumDelay - now.timeIntervalSince(first)
        guard remaining > 0 else {
            firstRequest = nil
            return 0
        }
        firstRequest = first
        return min(quietDelay, remaining)
    }

    mutating func reset() {
        firstRequest = nil
        lastRequest = nil
    }
}
