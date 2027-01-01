import SwiftUI

/// Logical grouping of settings categories in the vertical sidebar.
public enum SettingsCategoryGroup: String, CaseIterable, Identifiable, Sendable {
    case general
    case siteAndExtensions
    case advanced

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return L10n.tr("一般")
        case .siteAndExtensions: return L10n.tr("サイトと拡張機能")
        case .advanced: return L10n.tr("詳細")
        }
    }
}

/// Ordered categories displayed in the vertical settings sidebar.
/// Order: app-specific settings -> same order as URL-bar Site Control Center (Dark Mode, Ad Blocker, Passwords) -> Experimental last.
public enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case translation
    case power
    case darkMode
    case adBlock
    case passwords
    case experimental

    public var id: String { rawValue }

    public var group: SettingsCategoryGroup {
        switch self {
        case .appearance, .translation, .power:
            return .general
        case .passwords, .adBlock, .darkMode:
            return .siteAndExtensions
        case .experimental:
            return .advanced
        }
    }

    public var title: String {
        switch self {
        case .appearance: return L10n.tr("外観")
        case .translation: return L10n.tr("翻訳")
        case .power: return L10n.tr("省電力")
        case .passwords: return L10n.tr("パスワード")
        case .adBlock: return L10n.tr("広告ブロック")
        case .darkMode: return L10n.tr("ページの配色")
        case .experimental: return L10n.tr("実験的機能")
        }
    }

    public var subtitle: String {
        switch self {
        case .appearance: return L10n.tr("フォント・UI スケール・レイアウト")
        case .translation: return L10n.tr("オンデバイス翻訳の動作とサイト別ルール")
        case .power: return L10n.tr("バックグラウンドタブの休止・バッテリー管理")
        case .passwords: return L10n.tr("Bitwarden 連携・パスキー・Touch ID")
        case .adBlock: return L10n.tr("広告・トラッカー遮断とカスタムフィルタ")
        case .darkMode: return L10n.tr("ダーク / ライト配色と色調・カスタム CSS")
        case .experimental: return L10n.tr("WebKit SPI・開発者ツール・プロセス診断")
        }
    }

    public var iconName: String {
        switch self {
        case .appearance: return "paintbrush.fill"
        case .translation: return "translate"
        case .power: return "leaf.fill"
        case .passwords: return "key.fill"
        case .adBlock: return "shield.lefthalf.filled"
        case .darkMode: return "circle.lefthalf.filled"
        case .experimental: return "cpu"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .appearance: return .blue
        case .translation: return .indigo
        case .power: return .green
        case .passwords: return .orange
        case .adBlock: return .teal
        case .darkMode: return .purple
        case .experimental: return .gray
        }
    }

    public static func categories(in group: SettingsCategoryGroup) -> [SettingsCategory] {
        allCases.filter { $0.group == group }
    }
}
