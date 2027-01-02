import Foundation

public enum CommandBarMode: Equatable, Sendable {
    case newTab
    case editCurrentURL
    case newTabInFolder(UUID)
    /// 選んだタブや URL を、表示中のタブの右に並べる。
    case splitView
}

public enum LibrarySection: String, CaseIterable, Identifiable, Sendable {
    case spaces, history, downloads, activity
    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .spaces: return L10n.string("menu.spaces")
        case .history: return L10n.tr("履歴")
        case .downloads: return L10n.tr("ダウンロード")
        case .activity: return L10n.tr("アクティビティ")
        }
    }
}

public enum SiteControlTab: String, CaseIterable, Identifiable, Sendable {
    case overview = "Site"
    case darkMode = "Dark"
    case adBlock = "AdBlock"
    case passwords = "Passwords"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .overview: return L10n.string("siteControl.overview")
        case .passwords: return L10n.string("siteControl.passwords")
        case .adBlock: return L10n.string("siteControl.adBlock")
        case .darkMode: return L10n.string("siteControl.darkMode")
        }
    }

    public var iconName: String {
        switch self {
        case .overview: return "globe"
        case .passwords: return "key.fill"
        case .adBlock: return "shield.lefthalf.filled"
        case .darkMode: return "circle.lefthalf.filled"
        }
    }
}

public enum PendingWebAuthnPrompt: Identifiable, Sendable {
    case get(WebAuthnGetRequest)
    case create(WebAuthnCreateRequest)

    public var id: String {
        switch self {
        case .get(let req): return req.id
        case .create(let req): return req.id
        }
    }

    public var tabID: UUID {
        switch self {
        case .get(let req): return req.tabID
        case .create(let req): return req.tabID
        }
    }

    public var rpId: String {
        switch self {
        case .get(let req): return req.rpId
        case .create(let req): return req.rpId
        }
    }
}

public struct PendingSavePasswordPrompt: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let urlString: String
    public let host: String
    public let title: String
    public let username: String
    public let password: String
}
