import Foundation
import SwiftUI

/// Named per-tab isolated cookie/storage container backed by `WKWebsiteDataStore(forIdentifier:)` (#92).
public struct TabSessionProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var color: RGBAColor

    public static let presetColors: [RGBAColor] = [
        RGBAColor(red: 0.36, green: 0.62, blue: 0.98), // Blue
        RGBAColor(red: 0.66, green: 0.46, blue: 0.96), // Purple
        RGBAColor(red: 0.28, green: 0.78, blue: 0.58), // Green
        RGBAColor(red: 0.96, green: 0.60, blue: 0.28), // Orange
        RGBAColor(red: 0.94, green: 0.42, blue: 0.58), // Pink
        RGBAColor(red: 0.26, green: 0.74, blue: 0.86)  // Teal
    ]

    public init(
        id: UUID = UUID(),
        name: String,
        color: RGBAColor = TabSessionProfile.presetColors[0]
    ) {
        self.id = id
        self.name = name
        self.color = color
    }
}

/// Snapshot of a closed tab kept in the LIFO reopen stack (`⌘⇧T`, #81).
public struct ClosedTabRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// 閉じる前のタブの ID。「元に戻す」で戻したときに、この記録を消すために使う。
    public let tabID: UUID
    public let title: String
    public let customTitle: String?
    public let urlString: String
    public let pinnedURLString: String?
    public let pinnedTitle: String?
    public let pinnedFaviconURLString: String?
    public let faviconURLString: String?
    public let isPinned: Bool
    public let isFavorite: Bool
    public let warmupPolicy: FavoriteWarmupPolicy?
    public let lastInitialLoadDurationMs: Int?
    public let folderID: UUID?
    public let sessionProfileID: UUID?
    public let spaceID: UUID
    public let closedAt: Date

    public init(tab: BrowserTab, spaceID: UUID, closedAt: Date = Date()) {
        self.id = UUID()
        self.tabID = tab.id
        self.title = tab.title
        self.customTitle = tab.customTitle
        self.urlString = tab.urlString
        self.pinnedURLString = tab.pinnedURLString
        self.pinnedTitle = tab.pinnedTitle
        self.pinnedFaviconURLString = tab.pinnedFaviconURLString
        self.faviconURLString = tab.faviconURLString
        self.isPinned = tab.isPinned
        self.isFavorite = tab.isFavorite
        self.warmupPolicy = tab.warmupPolicy
        self.lastInitialLoadDurationMs = tab.lastInitialLoadDurationMs
        self.folderID = tab.folderID
        self.sessionProfileID = tab.sessionProfileID
        self.spaceID = spaceID
        self.closedAt = closedAt
    }
}

/// 起動時の暖気の対象が 1 件もない理由。設定画面に表示する。
public enum StartupPrewarmBlocker: Equatable, Sendable {
    case lowPowerWithoutAlwaysTile
    case thermalPressure
    case allTilesOff

    public var explanation: String {
        switch self {
        case .lowPowerWithoutAlwaysTile:
            return L10n.tr("低電力モード中のため、起動時に暖気するタイルは 0 件です。タイルを右クリックして「バックグラウンド暖気」→「常に暖気」にすると対象になります。")
        case .thermalPressure:
            return L10n.tr("本体が高温のため、起動時の暖気を止めています。")
        case .allTilesOff:
            return L10n.tr("すべてのタイルの暖気がオフのため、起動時に暖気するタイルは 0 件です。")
        }
    }
}

/// タイル（共有お気に入り）単位のバックグラウンド暖気ポリシー (#162)。
/// - `automatic`: グローバル設定と過去の初回ロード時間（自動学習）に応じて優先暖気
/// - `always`: バッテリー駆動時も含めて最優先で暖気＆凍結待機（muse.ai 等の重い SPA 向け）
/// - `off`: 自動暖気・ホバー先読みの対象外（クリック時のみ読み込み）
public enum FavoriteWarmupPolicy: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case automatic
    case always
    case off

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .automatic: return L10n.tr("自動（遅いサイトを優先）")
        case .always: return L10n.tr("常に暖気（凍結待機）")
        case .off: return L10n.tr("オフ")
        }
    }

    public var shortLabel: String {
        switch self {
        case .automatic: return L10n.tr("自動")
        case .always: return L10n.tr("常に暖気")
        case .off: return L10n.tr("オフ")
        }
    }
}

public struct BrowserTab: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    /// User-assigned display name set via inline tab rename (#74). When non-empty, overrides live page titles.
    public var customTitle: String?
    public var urlString: String
    /// Original URL remembered when pinned/favorited so Arc-style reset works.
    public var pinnedURLString: String?
    /// Original title remembered when pinned/favorited so reset restores the home title.
    public var pinnedTitle: String?
    /// Original favicon URL remembered when pinned/favorited so reset restores the home icon.
    public var pinnedFaviconURLString: String?
    /// Last live `<link rel="icon">` URL reported by the loaded webpage, persisted so redirect-heavy sites (e.g. Gmail) keep their true icon across restarts.
    public var faviconURLString: String?
    public var isPinned: Bool
    public var isFavorite: Bool
    /// タイル単位のバックグラウンド暖気ポリシー（未設定時は `.automatic`、#162）。
    public var warmupPolicy: FavoriteWarmupPolicy?
    /// 最近の初回コールドロード所要時間（ミリ秒）。重い SPA（例: muse.ai, ChatGPT）の優先暖気学習に利用する (#162)。
    public var lastInitialLoadDurationMs: Int?
    /// When set, this pinned tab belongs inside a Space folder.
    public var folderID: UUID?
    /// Optional per-tab isolated `WKWebsiteDataStore` container ID overriding the Space/Grid default (#92).
    public var sessionProfileID: UUID?
    public var createdAt: Date
    public var lastAccessedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "New Tab",
        customTitle: String? = nil,
        urlString: String = "https://www.google.com",
        pinnedURLString: String? = nil,
        pinnedTitle: String? = nil,
        pinnedFaviconURLString: String? = nil,
        faviconURLString: String? = nil,
        isPinned: Bool = false,
        isFavorite: Bool = false,
        warmupPolicy: FavoriteWarmupPolicy? = nil,
        lastInitialLoadDurationMs: Int? = nil,
        folderID: UUID? = nil,
        sessionProfileID: UUID? = nil,
        createdAt: Date = Date(),
        lastAccessedAt: Date = Date()
    ) {
        let resolvedPinned = isPinned || (folderID != nil)
        let isPersistent = resolvedPinned || isFavorite
        self.id = id
        self.title = title
        self.customTitle = customTitle
        self.urlString = urlString
        self.pinnedURLString = pinnedURLString ?? (isPersistent ? urlString : nil)
        self.pinnedTitle = pinnedTitle ?? (isPersistent ? title : nil)
        self.pinnedFaviconURLString = pinnedFaviconURLString ?? (isPersistent ? faviconURLString : nil)
        self.faviconURLString = faviconURLString
        self.isPinned = resolvedPinned
        self.isFavorite = isFavorite
        self.warmupPolicy = warmupPolicy
        self.lastInitialLoadDurationMs = lastInitialLoadDurationMs
        self.folderID = folderID
        self.sessionProfileID = sessionProfileID
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, customTitle, urlString, pinnedURLString, pinnedTitle, pinnedFaviconURLString, faviconURLString, isPinned, isFavorite, warmupPolicy, lastInitialLoadDurationMs, folderID, sessionProfileID, createdAt, lastAccessedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        urlString = try c.decode(String.self, forKey: .urlString)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        warmupPolicy = try c.decodeIfPresent(FavoriteWarmupPolicy.self, forKey: .warmupPolicy)
        lastInitialLoadDurationMs = try c.decodeIfPresent(Int.self, forKey: .lastInitialLoadDurationMs)
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        sessionProfileID = try c.decodeIfPresent(UUID.self, forKey: .sessionProfileID)
        let isPersistent = isPinned || isFavorite
        pinnedURLString = try c.decodeIfPresent(String.self, forKey: .pinnedURLString)
            ?? (isPersistent ? urlString : nil)
        pinnedTitle = try c.decodeIfPresent(String.self, forKey: .pinnedTitle)
            ?? (isPersistent ? title : nil)
        faviconURLString = try c.decodeIfPresent(String.self, forKey: .faviconURLString)
        pinnedFaviconURLString = try c.decodeIfPresent(String.self, forKey: .pinnedFaviconURLString)
            ?? (isPersistent ? faviconURLString : nil)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastAccessedAt = try c.decodeIfPresent(Date.self, forKey: .lastAccessedAt) ?? Date()
    }

    /// タイル単位の有効な暖気ポリシー（未設定時は `.automatic`）。
    public var resolvedWarmupPolicy: FavoriteWarmupPolicy {
        warmupPolicy ?? .automatic
    }

    public var url: URL? {
        URL(string: urlString)
    }

    public var homeURL: URL? {
        URL(string: pinnedURLString ?? urlString)
    }

    public var faviconURL: URL? {
        guard let faviconURLString, !faviconURLString.isEmpty else { return nil }
        return URL(string: faviconURLString)
    }

    public var pinnedFaviconURL: URL? {
        guard let pinnedFaviconURLString, !pinnedFaviconURLString.isEmpty else { return nil }
        return URL(string: pinnedFaviconURLString)
    }

    public var displayHost: String {
        URLResolver.host(for: url) ?? urlString
    }

    public var displayTitle: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return displayHost.isEmpty ? "New Tab" : displayHost
    }

    public var canResetToPinnedURL: Bool {
        isAwayFromPinnedURL(currentURLString: urlString)
    }

    /// Base ("original") title for a Stock/Grid tab: user-assigned `customTitle` if set,
    /// otherwise `pinnedTitle`, otherwise `title` / host.
    public var stockOriginTitle: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if isPinned || isFavorite,
           let pinned = pinnedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pinned.isEmpty {
            return pinned
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let host = URLResolver.host(for: homeURL ?? url), !host.isEmpty {
            return host
        }
        return "New Tab"
    }

    /// Current page title (ignoring `customTitle`), used as the right-hand part of
    /// `{origin}/{current}` when a Stock tab has navigated away from its original URL (#96).
    public func currentPageTitle(liveTitle: String? = nil) -> String {
        if let live = liveTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !live.isEmpty {
            return live
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return displayHost.isEmpty ? "New Tab" : displayHost
    }

    /// Returns `(origin, navigatedCurrent)` for rendering a sidebar tab row (#96).
    /// When a Stock tab is navigated away from its original Stock URL, `navigatedCurrent` is non-nil
    /// so the row displays `{origin}/{navigatedCurrent}` even when `customTitle` is set.
    public func sidebarTitleDisplay(
        liveTitle: String? = nil,
        currentURLString: String? = nil
    ) -> (origin: String, navigatedCurrent: String?) {
        let effectiveURL = currentURLString ?? urlString
        if isPinned && isAwayFromPinnedURL(currentURLString: effectiveURL) {
            return (origin: stockOriginTitle, navigatedCurrent: currentPageTitle(liveTitle: liveTitle))
        }
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return (origin: custom, navigatedCurrent: nil)
        }
        if isPinned, let pinned = pinnedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pinned.isEmpty {
            return (origin: pinned, navigatedCurrent: nil)
        }
        return (origin: currentPageTitle(liveTitle: liveTitle), navigatedCurrent: nil)
    }

    /// Flattened sidebar row title string (`{origin}/{current}` when a Stock tab navigated away).
    public func sidebarRowTitle(liveTitle: String? = nil, currentURLString: String? = nil) -> String {
        let parts = sidebarTitleDisplay(liveTitle: liveTitle, currentURLString: currentURLString)
        if let current = parts.navigatedCurrent {
            return "\(parts.origin)/\(current)"
        }
        return parts.origin
    }

    /// True when a Stock tab should show the `-` reset button instead of the `×` delete button (#96).
    /// Matches Arc: `-` appears ONLY when navigated away from the original Stock URL;
    /// at the original URL, `×` is shown so clicking it deletes the tab in one click.
    public func showsStockResetMinusButton(currentURLString: String? = nil) -> Bool {
        isPinned && isAwayFromPinnedURL(currentURLString: currentURLString ?? urlString)
    }

    /// Returns true when this pinned/favorite tab has navigated away from its fixed home URL,
    /// ignoring trivial trailing-slash or host-casing differences.
    public func isAwayFromPinnedURL(currentURLString: String?) -> Bool {
        guard (isPinned || isFavorite), let pinned = pinnedURLString, !pinned.isEmpty else {
            return false
        }
        guard let current = currentURLString, !current.isEmpty else {
            return false
        }
        return Self.normalizedURLKey(pinned) != Self.normalizedURLKey(current)
    }

    private static func normalizedURLKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path == "/" {
            components.path = ""
        } else if components.path.hasSuffix("/") {
            components.path = String(components.path.dropLast())
        }
        return components.string ?? trimmed
    }

    /// 今のページを、ストック / タイルが戻る先にする (#214)。自分で付けたタブ名は変えない。
    public mutating func adoptCurrentPageAsPinnedHome() {
        guard isPinned || isFavorite, !urlString.isEmpty else { return }
        pinnedURLString = urlString
        pinnedTitle = title
        pinnedFaviconURLString = faviconURLString
    }

    /// Resets a pinned or favorite tab back to its fixed home URL, title, and favicon.
    public mutating func resetToPinnedHome() {
        guard isPinned || isFavorite else { return }
        if let pinnedURL = pinnedURLString, !pinnedURL.isEmpty {
            urlString = pinnedURL
        }
        if let pinnedTitle, !pinnedTitle.isEmpty {
            title = pinnedTitle
        }
        if let pinnedFaviconURLString, !pinnedFaviconURLString.isEmpty {
            faviconURLString = pinnedFaviconURLString
        }
    }
}
