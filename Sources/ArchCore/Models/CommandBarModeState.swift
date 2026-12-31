/// コマンドバーの入力モード。スペースはモード切り替えの操作として取り込み、入力欄には残さない (#177)。
public enum CommandBarModeState: Equatable, Sendable {
    /// 通常の検索。
    case search
    /// モード選択画面（スペース 2 回）。
    case picker
    /// 特定のモードで検索中。
    case mode(CommandBarSpecialMode)

    public var activeMode: CommandBarSpecialMode? {
        if case .mode(let mode) = self { return mode }
        return nil
    }

    /// 入力の変化がモード切り替えなら、次の状態と入力欄に残す文字列を返す。通常の入力なら nil。
    public func consumingSpaces(oldQuery: String, newQuery: String) -> (state: Self, query: String)? {
        let rest = String(newQuery.drop(while: \.isWhitespace))
        let spaces = newQuery.count - rest.count
        guard spaces > 0 else { return nil }
        switch self {
        case .search:
            return (spaces == 1 ? .mode(.history) : .picker, rest)
        case .mode(.history) where oldQuery.isEmpty:
            return (.picker, rest)
        case .picker:
            return (.picker, rest)
        case .mode:
            return nil
        }
    }

    /// delete で 1 段戻る先。戻らず文字の削除に任せるときは nil。
    public func deletingBackward(query: String) -> Self? {
        self != .search && query.isEmpty ? .search : nil
    }

    /// esc で戻る先。nil はコマンドバーを閉じる。
    public func escaping() -> Self? {
        self == .picker ? .search : nil
    }
}
