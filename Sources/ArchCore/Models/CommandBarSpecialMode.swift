import Foundation

/// コマンドバーの先頭スペースで起動する特殊モード (#158)。
public enum CommandBarSpecialMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case history
    case stock
    case tabs
    case archive
    case actions
    case calc

    /// 空スペース 2 回で表示するモード選択一覧。
    public static let pickerModes: [CommandBarSpecialMode] = [
        .stock, .tabs, .archive, .actions, .calc
    ]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .history: return L10n.tr("履歴")
        case .stock:   return L10n.tr("ストック")
        case .tabs:    return L10n.tr("タブ")
        case .archive: return L10n.tr("アーカイブ")
        case .actions: return L10n.tr("アクション")
        case .calc:    return L10n.tr("クイック計算")
        }
    }

    public var subtitle: String {
        switch self {
        case .history: return L10n.tr("閲覧履歴を検索（スペース 1 回）")
        case .stock:   return L10n.tr("全スペース横断でストック・グリッドを検索")
        case .tabs:    return L10n.tr("全スペース横断で開いているタブを検索")
        case .archive: return L10n.tr("アーカイブ済みの履歴を検索")
        case .actions: return L10n.tr("ブラウザ操作・コマンドを実行")
        case .calc:    return L10n.tr("数式を計算して結果をコピー")
        }
    }

    public var placeholder: String {
        switch self {
        case .history: return L10n.tr("履歴を検索…（もう 1 回スペースでモード選択）")
        case .stock:   return L10n.tr("全スペースのストック・フォルダを検索…")
        case .tabs:    return L10n.tr("全スペースのタブを検索…")
        case .archive: return L10n.tr("アーカイブ済み履歴を検索…")
        case .actions: return L10n.tr("コマンドを検索…")
        case .calc:    return L10n.tr("例: (1980 + 500) * 1.1")
        }
    }

    public var iconName: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .stock:   return ArchSymbol.stock.rawValue
        case .tabs:    return "rectangle.on.rectangle"
        case .archive: return "archivebox.fill"
        case .actions: return "command"
        case .calc:    return "function"
        }
    }

    public var searchAliases: [String] {
        switch self {
        case .history: return ["履歴", "history", "rireki", "h"]
        case .stock:   return ["ストック", "stock", "pin", "grid", "s"]
        case .tabs:    return ["タブ", "tab", "tabs", "t"]
        case .archive: return ["アーカイブ", "archive", "bookmark", "a"]
        case .actions: return ["アクション", "action", "actions", "command", ">"]
        case .calc:    return ["計算", "クイック計算", "calc", "calculator", "math", "="]
        }
    }

    public func matches(filter rawFilter: String) -> Bool {
        let f = rawFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !f.isEmpty else { return true }
        return searchAliases.contains { $0.lowercased().contains(f) }
    }
}

/// 先頭スペース入力の判定結果 (#158)。
public enum CommandBarLeadingSpaceTrigger: Equatable, Sendable {
    /// 先頭スペース 1 回 → 履歴モード（`query` は先頭 1 スペースを除いた文字列）。
    case history(query: String)
    /// 先頭スペース 2 回以上 → モード選択画面（`filter` は絞り込み語）。
    case modePicker(filter: String)
}
