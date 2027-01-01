import Foundation

/// 休止したタブの「戻る / 進む」履歴とスクロール位置。入力内容を含みうるので、ディスクには書かない。
internal struct SuspendedPageStates {
    private static let limit = 60
    private var states: [UUID: (urlString: String, state: Any)] = [:]
    private var order: [UUID] = []

    /// 休止をまたいで引き継がない理由。ホームへ戻す場合と、ログインの入れ物が変わる場合。
    private static let discardedReasons: Set<String> = [
        "closeOrSleepPinned", "sessionChanged", "sessionDeleted", "spaceDeleted"
    ]

    static func keepsState(for reason: String) -> Bool { !discardedReasons.contains(reason) }

    mutating func store(_ state: Any, urlString: String, for id: UUID) {
        remove(id)
        states[id] = (urlString, state)
        order.append(id)
        if order.count > Self.limit { states.removeValue(forKey: order.removeFirst()) }
    }

    /// 保存時と同じページを開き直す場合だけ返す。
    mutating func take(_ id: UUID, matching urlString: String) -> Any? {
        defer { remove(id) }
        guard let saved = states[id], saved.urlString == urlString else { return nil }
        return saved.state
    }

    mutating func remove(_ id: UUID) {
        guard states.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
    }

    /// 閉じたタブを別の ID で開き直すときに引き継ぐ。
    mutating func move(from old: UUID, to new: UUID) {
        guard let saved = states[old] else { return }
        remove(old)
        store(saved.state, urlString: saved.urlString, for: new)
    }
}
