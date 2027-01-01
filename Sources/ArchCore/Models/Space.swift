import Foundation
import SwiftUI

public struct Space: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// macOS 標準カラーセットによるスペース色（唯一の真実源・デフォルト: グレー、#159）。
    public var themeColor: SpaceThemeColor
    /// 後方互換のための算出プロパティ（`themeColor` から導出）。
    public var primaryColor: RGBAColor { themeColor.darkPrimary }
    /// 後方互換のための算出プロパティ（`themeColor` から導出）。
    public var secondaryColor: RGBAColor { themeColor.darkSecondary }
    /// Unique identifier for WKWebsiteDataStore(forIdentifier:) to isolate cookies/storage per Space.
    public var profileID: UUID
    public var folders: [TabFolder]
    public var tabs: [BrowserTab]
    public var activeTabID: UUID?
    /// 左右に並べているタブの組。
    public var split: TabSplit?
    /// When true, the Space is archived (hidden from the bottom switcher, WebViews unloaded, preserved in Library).
    public var isArchived: Bool
    public var archivedAt: Date?
    /// When true, the Pinned tabs & folders section under the Space header is collapsed.
    public var isPinnedSectionCollapsed: Bool
    /// Enable macOS behind-window vibrancy blur for this Space's sidebar/backdrop.
    public var isSidebarBlurEnabled: Bool
    /// NSVisualEffectView material preset used when blur is enabled for this Space.
    public var sidebarBlurMaterial: SidebarBlurMaterial
    /// Opacity of this Space's theme gradient over the vibrancy blur (0.0...1.0).
    public var sidebarThemeOpacity: Double

    public init(
        id: UUID = UUID(),
        name: String,
        themeColor: SpaceThemeColor? = nil,
        primaryColor: RGBAColor? = nil,
        secondaryColor: RGBAColor? = nil,
        profileID: UUID = UUID(),
        folders: [TabFolder] = [],
        tabs: [BrowserTab] = [],
        activeTabID: UUID? = nil,
        isArchived: Bool = false,
        archivedAt: Date? = nil,
        isPinnedSectionCollapsed: Bool = false,
        isSidebarBlurEnabled: Bool = true,
        sidebarBlurMaterial: SidebarBlurMaterial = .hudWindow,
        sidebarThemeOpacity: Double = 0.60
    ) {
        let resolvedTheme: SpaceThemeColor
        if let themeColor {
            resolvedTheme = themeColor
        } else if let primaryColor {
            resolvedTheme = SpaceThemeColor.nearest(from: primaryColor, secondary: secondaryColor ?? primaryColor)
        } else {
            resolvedTheme = .default
        }
        self.id = id
        self.name = name
        self.themeColor = resolvedTheme
        self.profileID = profileID
        self.folders = folders
        self.tabs = tabs
        self.activeTabID = activeTabID ?? tabs.first?.id
        self.isArchived = isArchived
        self.archivedAt = archivedAt
        self.isPinnedSectionCollapsed = isPinnedSectionCollapsed
        self.isSidebarBlurEnabled = isSidebarBlurEnabled
        self.sidebarBlurMaterial = sidebarBlurMaterial
        self.sidebarThemeOpacity = max(0.0, min(1.0, sidebarThemeOpacity))
    }

    private enum CodingKeys: String, CodingKey {
        case split
        case id, name, themeColor, profileID, folders, tabs, activeTabID, isArchived, archivedAt, isPinnedSectionCollapsed
        case isSidebarBlurEnabled, sidebarBlurMaterial, sidebarThemeOpacity
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case primaryColor, secondaryColor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        if let explicitTheme = try c.decodeIfPresent(SpaceThemeColor.self, forKey: .themeColor) {
            themeColor = explicitTheme
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let decodedPrimary = try legacy.decodeIfPresent(RGBAColor.self, forKey: .primaryColor)
            let decodedSecondary = try legacy.decodeIfPresent(RGBAColor.self, forKey: .secondaryColor)
            if let decodedPrimary {
                themeColor = SpaceThemeColor.nearest(from: decodedPrimary, secondary: decodedSecondary ?? decodedPrimary)
            } else {
                themeColor = .default
            }
        }
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID) ?? UUID()
        folders = try c.decodeIfPresent([TabFolder].self, forKey: .folders) ?? []
        tabs = try c.decodeIfPresent([BrowserTab].self, forKey: .tabs) ?? []
        activeTabID = try c.decodeIfPresent(UUID.self, forKey: .activeTabID)
        split = try? c.decodeIfPresent(TabSplit.self, forKey: .split)
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        isPinnedSectionCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isPinnedSectionCollapsed) ?? false
        isSidebarBlurEnabled = try c.decodeIfPresent(Bool.self, forKey: .isSidebarBlurEnabled) ?? true
        sidebarBlurMaterial = try c.decodeIfPresent(SidebarBlurMaterial.self, forKey: .sidebarBlurMaterial) ?? .hudWindow
        let decodedOpacity = try c.decodeIfPresent(Double.self, forKey: .sidebarThemeOpacity) ?? 0.60
        sidebarThemeOpacity = max(0.0, min(1.0, decodedOpacity))
    }

    /// True when this Space uses the default neutral gray theme.
    public var isAchromaticDarkTheme: Bool {
        themeColor == .gray
    }

    /// Effective primary background color matched to Dark / Light Mode (#159).
    public func effectivePrimaryColor(isSystemDarkMode: Bool) -> RGBAColor {
        isSystemDarkMode ? themeColor.darkPrimary : themeColor.lightPrimary
    }

    /// Effective secondary background color matched to Dark / Light Mode (#159).
    public func effectiveSecondaryColor(isSystemDarkMode: Bool) -> RGBAColor {
        isSystemDarkMode ? themeColor.darkSecondary : themeColor.lightSecondary
    }

    /// Whether the Space chrome is visually dark under the given macOS system appearance.
    public func effectiveIsDark(isSystemDarkMode: Bool) -> Bool {
        effectivePrimaryColor(isSystemDarkMode: isSystemDarkMode).isDark
    }

    public var favoriteTabs: [BrowserTab] {
        tabs.filter { $0.isFavorite }
    }

    /// Top-level pinned tabs (not inside any folder)
    public var topLevelPinnedTabs: [BrowserTab] {
        tabs.filter { $0.isPinned && !$0.isFavorite && $0.folderID == nil }
    }

    /// All pinned tabs (including those inside folders)
    public var pinnedTabs: [BrowserTab] {
        tabs.filter { $0.isPinned && !$0.isFavorite }
    }

    public var todayTabs: [BrowserTab] {
        tabs.filter { !$0.isPinned && !$0.isFavorite }
    }

    public func childFolders(of parentID: UUID?) -> [TabFolder] {
        folders.filter { $0.parentFolderID == parentID }
    }

    public func tabs(inFolder folderID: UUID) -> [BrowserTab] {
        tabs.filter { $0.isPinned && !$0.isFavorite && $0.folderID == folderID }
    }

    /// Flattened visual order for Cmd+1...9 and Cmd+Opt+Up/Down navigation.
    public var orderedVisibleTabs: [BrowserTab] {
        var result: [BrowserTab] = []
        result.append(contentsOf: favoriteTabs)

        if !isPinnedSectionCollapsed {
            result.append(contentsOf: topLevelPinnedTabs)

            func collectFolder(_ folder: TabFolder) {
                guard folder.isExpanded else { return }
                result.append(contentsOf: tabs(inFolder: folder.id))
                for sub in childFolders(of: folder.id) {
                    collectFolder(sub)
                }
            }
            for rootFolder in childFolders(of: nil) {
                collectFolder(rootFolder)
            }
        }
        result.append(contentsOf: todayTabs)
        return result
    }
}
