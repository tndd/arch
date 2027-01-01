import Foundation
import SwiftUI

public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    public var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    public var chroma: Double {
        max(red, max(green, blue)) - min(red, min(green, blue))
    }

    public var isDark: Bool {
        luminance < 0.55
    }

    /// True for black / charcoal / neutral dark colors (e.g. Arc Graphite) that should adapt
    /// to a bright light surface when macOS is in Light Mode, without affecting colorful spaces.
    public var isAchromaticDark: Bool {
        luminance < 0.35 && chroma <= 0.08
    }

    public static let lightModeNeutralPrimary = RGBAColor(red: 0.93, green: 0.93, blue: 0.95)
    public static let lightModeNeutralSecondary = RGBAColor(red: 0.88, green: 0.885, blue: 0.91)

    /// 後方互換用のプリセット一覧（macOS 標準 7 色セット、先頭はデフォルトのグレー #159）。
    public static let presets: [(name: String, primary: RGBAColor, secondary: RGBAColor)] =
        SpaceThemeColor.paletteOrder.map { ($0.englishName, $0.darkPrimary, $0.darkSecondary) }
}

/// macOS 標準カラーセット（Finder タグ 7 色準拠、デフォルト: グレー）によるスペーステーマ色 (#159)。
/// アイコンの代替となるドット色および Dark / Light 最適化済みの背景グラデーションを一元管理する。
public enum SpaceThemeColor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case gray
    case red
    case orange
    case yellow
    case green
    case blue
    case purple

    public static let `default`: SpaceThemeColor = .gray

    public static let paletteOrder: [SpaceThemeColor] = [
        .gray, .red, .orange, .yellow, .green, .blue, .purple
    ]

    public var id: String { rawValue }

    public var englishName: String {
        switch self {
        case .gray:   return "Gray"
        case .red:    return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green:  return "Green"
        case .blue:   return "Blue"
        case .purple: return "Purple"
        }
    }

    public var localizedName: String {
        switch self {
        case .gray:   return L10n.string("folderColor.gray")
        case .red:    return L10n.string("folderColor.red")
        case .orange: return L10n.string("folderColor.orange")
        case .yellow: return L10n.string("folderColor.yellow")
        case .green:  return L10n.string("folderColor.green")
        case .blue:   return L10n.string("folderColor.blue")
        case .purple: return L10n.string("folderColor.purple")
        }
    }

    /// ダーク背景上で鮮明に識別できる macOS 標準アクセント色（`FolderAccentColor.darkRGBA` と統一）。
    public var accentDarkRGBA: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.5961, green: 0.5961, blue: 0.6157)
        case .red:    return RGBAColor(red: 1.0000, green: 0.2706, blue: 0.2275)
        case .orange: return RGBAColor(red: 1.0000, green: 0.6235, blue: 0.0392)
        case .yellow: return RGBAColor(red: 1.0000, green: 0.8392, blue: 0.0392)
        case .green:  return RGBAColor(red: 0.1882, green: 0.8196, blue: 0.3451)
        case .blue:   return RGBAColor(red: 0.0392, green: 0.5176, blue: 1.0000)
        case .purple: return RGBAColor(red: 0.7490, green: 0.3529, blue: 0.9490)
        }
    }

    /// ライト背景上で鮮明に識別できる macOS Finder タグ標準アクセント色。
    public var accentLightRGBA: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.4314, green: 0.4314, blue: 0.4471)
        case .red:    return RGBAColor(red: 0.9765, green: 0.2078, blue: 0.1647)
        case .orange: return RGBAColor(red: 0.9098, green: 0.4941, blue: 0.0000)
        case .yellow: return RGBAColor(red: 0.9098, green: 0.7098, blue: 0.0000)
        case .green:  return RGBAColor(red: 0.0667, green: 0.7137, blue: 0.1608)
        case .blue:   return RGBAColor(red: 0.0000, green: 0.4392, blue: 0.9569)
        case .purple: return RGBAColor(red: 0.6157, green: 0.2863, blue: 0.7765)
        }
    }

    public func accentRGBA(isDarkTheme: Bool) -> RGBAColor {
        isDarkTheme ? accentDarkRGBA : accentLightRGBA
    }

    public func accentColor(isDarkTheme: Bool) -> Color {
        accentRGBA(isDarkTheme: isDarkTheme).color
    }

    /// Dark Mode 用の深みのある同系色サイドバー背景（上端：暗め、すりガラスと馴染む上暗→下明設計）。
    public var darkPrimary: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.13, green: 0.13, blue: 0.16)
        case .red:    return RGBAColor(red: 0.26, green: 0.10, blue: 0.13)
        case .orange: return RGBAColor(red: 0.26, green: 0.14, blue: 0.08)
        case .yellow: return RGBAColor(red: 0.24, green: 0.19, blue: 0.08)
        case .green:  return RGBAColor(red: 0.09, green: 0.20, blue: 0.16)
        case .blue:   return RGBAColor(red: 0.10, green: 0.18, blue: 0.30)
        case .purple: return RGBAColor(red: 0.16, green: 0.12, blue: 0.27)
        }
    }

    /// Dark Mode 用の深みのある同系色サイドバー背景（下端：やや明るく抜ける）。
    public var darkSecondary: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.175, green: 0.18, blue: 0.22)
        case .red:    return RGBAColor(red: 0.38, green: 0.15, blue: 0.18)
        case .orange: return RGBAColor(red: 0.38, green: 0.22, blue: 0.11)
        case .yellow: return RGBAColor(red: 0.35, green: 0.28, blue: 0.11)
        case .green:  return RGBAColor(red: 0.14, green: 0.30, blue: 0.23)
        case .blue:   return RGBAColor(red: 0.13, green: 0.28, blue: 0.42)
        case .purple: return RGBAColor(red: 0.25, green: 0.16, blue: 0.37)
        }
    }

    /// Light Mode 用の白濁を抑えた清涼な淡色サイドバー背景（上端：明るめ）。
    public var lightPrimary: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.94, green: 0.94, blue: 0.96)
        case .red:    return RGBAColor(red: 0.97, green: 0.91, blue: 0.91)
        case .orange: return RGBAColor(red: 0.97, green: 0.93, blue: 0.88)
        case .yellow: return RGBAColor(red: 0.97, green: 0.96, blue: 0.88)
        case .green:  return RGBAColor(red: 0.90, green: 0.96, blue: 0.92)
        case .blue:   return RGBAColor(red: 0.90, green: 0.94, blue: 0.98)
        case .purple: return RGBAColor(red: 0.94, green: 0.91, blue: 0.98)
        }
    }

    /// Light Mode 用の白濁を抑えた清涼な淡色サイドバー背景（下端：わずかに深みを付与）。
    public var lightSecondary: RGBAColor {
        switch self {
        case .gray:   return RGBAColor(red: 0.89, green: 0.90, blue: 0.93)
        case .red:    return RGBAColor(red: 0.94, green: 0.85, blue: 0.86)
        case .orange: return RGBAColor(red: 0.94, green: 0.88, blue: 0.81)
        case .yellow: return RGBAColor(red: 0.94, green: 0.92, blue: 0.81)
        case .green:  return RGBAColor(red: 0.83, green: 0.92, blue: 0.87)
        case .blue:   return RGBAColor(red: 0.83, green: 0.89, blue: 0.96)
        case .purple: return RGBAColor(red: 0.88, green: 0.85, blue: 0.95)
        }
    }

    /// 旧 `state.json` の任意 RGB 値から最も近い macOS 標準色へマッピングする移行ヘルパー (#159)。
    public static func nearest(from primary: RGBAColor, secondary: RGBAColor) -> SpaceThemeColor {
        for preset in Self.paletteOrder {
            if preset.darkPrimary == primary || preset.lightPrimary == primary {
                return preset
            }
        }
        let sample = secondary.chroma > primary.chroma ? secondary : primary
        if sample.chroma <= 0.08 {
            return .gray
        }
        let maxC = max(sample.red, max(sample.green, sample.blue))
        let minC = min(sample.red, min(sample.green, sample.blue))
        let delta = maxC - minC
        var hue: Double = 0
        if delta > 0.0001 {
            if maxC == sample.red {
                hue = ((sample.green - sample.blue) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == sample.green {
                hue = ((sample.blue - sample.red) / delta) + 2.0
            } else {
                hue = ((sample.red - sample.green) / delta) + 4.0
            }
            hue *= 60.0
            if hue < 0 { hue += 360.0 }
        }
        switch hue {
        case 0..<20, 330...360:
            return .red
        case 20..<46:
            return .orange
        case 46..<75:
            return .yellow
        case 75..<175:
            return .green
        case 175..<250:
            return .blue
        default:
            return .purple
        }
    }
}

public struct HistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    /// User-assigned display name set via inline tab rename (#74). When non-empty, overrides live page titles.
    public var customTitle: String?
    public var urlString: String
    public var visitedAt: Date
    public var spaceID: UUID?
    /// Whether the user archived this history entry into the Archive tab (#145).
    public var isArchived: Bool
    /// Timestamp when the entry was archived, if archived (#145).
    public var archivedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        urlString: String,
        visitedAt: Date = Date(),
        spaceID: UUID? = nil,
        isArchived: Bool = false,
        archivedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
        self.spaceID = spaceID
        self.isArchived = isArchived
        self.archivedAt = archivedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, customTitle, urlString, visitedAt, spaceID, isArchived, archivedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        urlString = try c.decode(String.self, forKey: .urlString)
        visitedAt = try c.decode(Date.self, forKey: .visitedAt)
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
    }

    public var url: URL? {
        URL(string: urlString)
    }

    public var displayHost: String {
        URLResolver.host(for: url) ?? urlString
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? displayHost : trimmed
    }
}

/// Curated folder accent colors persisted on `TabFolder` (#98).
/// Provides distinct luminous sRGB tones for dark sidebars and richer, higher-contrast
/// tones for light sidebars so folder pills and guide bars remain vivid in both appearances.
public enum FolderAccentColor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case blue
    case lavender
    case mint
    case amber
    case rose
    case sky
    case coral
    case emerald
    case gray
    case red
    case orange
    case yellow
    case green
    case purple

    /// Exact 7 macOS Finder tag colors matching the reference screenshot left-to-right / top-to-bottom.
    public static let paletteOrder: [FolderAccentColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .gray
    ]

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .red: return L10n.string("folderColor.red")
        case .orange: return L10n.string("folderColor.orange")
        case .yellow: return L10n.string("folderColor.yellow")
        case .green: return L10n.string("folderColor.green")
        case .blue: return L10n.string("folderColor.blue")
        case .purple: return L10n.string("folderColor.purple")
        case .gray: return L10n.string("folderColor.gray")
        case .lavender: return L10n.string("folderColor.lavender")
        case .mint: return L10n.string("folderColor.mint")
        case .amber: return L10n.string("folderColor.amber")
        case .rose: return L10n.string("folderColor.rose")
        case .sky: return L10n.string("folderColor.sky")
        case .coral: return L10n.string("folderColor.coral")
        case .emerald: return L10n.string("folderColor.emerald")
        }
    }

    /// Vivid accent RGBA used on dark backgrounds (slightly brighter than lightRGBA for contrast).
    public var darkRGBA: RGBAColor {
        switch self {
        case .red:      return RGBAColor(red: 1.0000, green: 0.2706, blue: 0.2275)
        case .orange:   return RGBAColor(red: 1.0000, green: 0.6235, blue: 0.0392)
        case .yellow:   return RGBAColor(red: 1.0000, green: 0.8392, blue: 0.0392)
        case .green:    return RGBAColor(red: 0.1882, green: 0.8196, blue: 0.3451)
        case .blue:     return RGBAColor(red: 0.0392, green: 0.5176, blue: 1.0000)
        case .purple:   return RGBAColor(red: 0.7490, green: 0.3529, blue: 0.9490)
        case .gray:     return RGBAColor(red: 0.5961, green: 0.5961, blue: 0.6157)
        case .lavender: return RGBAColor(red: 0.7490, green: 0.3529, blue: 0.9490)
        case .mint:     return RGBAColor(red: 0.39, green: 0.90, blue: 0.89)
        case .amber:    return RGBAColor(red: 1.0000, green: 0.6235, blue: 0.0392)
        case .rose:     return RGBAColor(red: 1.00, green: 0.22, blue: 0.37)
        case .sky:      return RGBAColor(red: 0.39, green: 0.82, blue: 1.00)
        case .coral:    return RGBAColor(red: 1.0000, green: 0.2706, blue: 0.2275)
        case .emerald:  return RGBAColor(red: 0.1882, green: 0.8196, blue: 0.3451)
        }
    }

    /// Exact RGB values sampled from the macOS Finder tag color dots.
    public var lightRGBA: RGBAColor {
        switch self {
        case .red:      return RGBAColor(red: 0.9765, green: 0.2078, blue: 0.1647) // #F9352A
        case .orange:   return RGBAColor(red: 0.9098, green: 0.4941, blue: 0.0000) // #E87E00
        case .yellow:   return RGBAColor(red: 0.9098, green: 0.7098, blue: 0.0000) // #E8B500
        case .green:    return RGBAColor(red: 0.0667, green: 0.7137, blue: 0.1608) // #11B629
        case .blue:     return RGBAColor(red: 0.0000, green: 0.4392, blue: 0.9569) // #0070F4
        case .purple:   return RGBAColor(red: 0.6157, green: 0.2863, blue: 0.7765) // #9D49C6
        case .gray:     return RGBAColor(red: 0.4314, green: 0.4314, blue: 0.4471) // #6E6E72
        case .lavender: return RGBAColor(red: 0.6157, green: 0.2863, blue: 0.7765)
        case .mint:     return RGBAColor(red: 0.00, green: 0.78, blue: 0.75)
        case .amber:    return RGBAColor(red: 0.9098, green: 0.4941, blue: 0.0000)
        case .rose:     return RGBAColor(red: 1.00, green: 0.18, blue: 0.33)
        case .sky:      return RGBAColor(red: 0.20, green: 0.68, blue: 0.90)
        case .coral:    return RGBAColor(red: 0.9765, green: 0.2078, blue: 0.1647)
        case .emerald:  return RGBAColor(red: 0.0667, green: 0.7137, blue: 0.1608)
        }
    }

    /// Hue-matched ink RGBA used for folder titles and disclosure triangles in Light Mode.
    public var lightLabelRGBA: RGBAColor {
        switch self {
        case .red:      return RGBAColor(red: 0.76, green: 0.12, blue: 0.08)
        case .orange:   return RGBAColor(red: 0.66, green: 0.34, blue: 0.00)
        case .yellow:   return RGBAColor(red: 0.56, green: 0.41, blue: 0.00)
        case .green:    return RGBAColor(red: 0.04, green: 0.46, blue: 0.12)
        case .blue:     return RGBAColor(red: 0.00, green: 0.32, blue: 0.74)
        case .purple:   return RGBAColor(red: 0.46, green: 0.16, blue: 0.62)
        case .gray:     return RGBAColor(red: 0.30, green: 0.30, blue: 0.32)
        case .lavender: return RGBAColor(red: 0.46, green: 0.16, blue: 0.62)
        case .mint:     return RGBAColor(red: 0.00, green: 0.44, blue: 0.42)
        case .amber:    return RGBAColor(red: 0.66, green: 0.34, blue: 0.00)
        case .rose:     return RGBAColor(red: 0.76, green: 0.08, blue: 0.23)
        case .sky:      return RGBAColor(red: 0.04, green: 0.44, blue: 0.64)
        case .coral:    return RGBAColor(red: 0.76, green: 0.12, blue: 0.08)
        case .emerald:  return RGBAColor(red: 0.04, green: 0.46, blue: 0.12)
        }
    }

    public func accentRGBA(isDarkTheme: Bool) -> RGBAColor {
        isDarkTheme ? darkRGBA : lightRGBA
    }

    public func accentColor(isDarkTheme: Bool) -> Color {
        accentRGBA(isDarkTheme: isDarkTheme).color
    }

    public func labelColor(isDarkTheme: Bool) -> Color {
        isDarkTheme ? darkRGBA.color.opacity(0.98) : lightLabelRGBA.color
    }

    /// Deterministic FNV-1a hash over the UUID's 16 raw bytes so legacy folders without a saved
    /// `color` field always resolve to the exact same color across restarts (unlike Swift's
    /// process-random `String.hashValue`, #98).
    public static func deterministicDefault(for id: UUID) -> FolderAccentColor {
        let all = Self.allCases
        var hash: UInt64 = 14_695_981_039_346_656_037
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        for b in bytes {
            hash ^= UInt64(b)
            hash &*= 1_099_511_628_211
        }
        return all[Int(hash % UInt64(all.count))]
    }

    /// Picks a distinct color for a newly created folder, preferring colors not already used
    /// by sibling folders in the same Space.
    public static func nextDefaultColor(excluding used: Set<FolderAccentColor>, fallbackID: UUID) -> FolderAccentColor {
        let unused = Self.paletteOrder.filter { !used.contains($0) }
        if !unused.isEmpty {
            let deterministic = deterministicDefault(for: fallbackID)
            if unused.contains(deterministic) {
                return deterministic
            }
            return unused[0]
        }
        return deterministicDefault(for: fallbackID)
    }
}

public struct TabFolder: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var iconName: String
    public var isExpanded: Bool
    public var parentFolderID: UUID?
    /// Persisted folder accent color (#98). Nil for legacy state.json entries, which resolve
    /// deterministically via `FolderAccentColor.deterministicDefault(for: id)`.
    public var color: FolderAccentColor?

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "folder",
        isExpanded: Bool = true,
        parentFolderID: UUID? = nil,
        color: FolderAccentColor? = nil
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.isExpanded = isExpanded
        self.parentFolderID = parentFolderID
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, iconName, isExpanded, parentFolderID, color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        iconName = try c.decodeIfPresent(String.self, forKey: .iconName) ?? "folder"
        isExpanded = try c.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? true
        parentFolderID = try c.decodeIfPresent(UUID.self, forKey: .parentFolderID)
        color = try c.decodeIfPresent(FolderAccentColor.self, forKey: .color)
    }

    public var resolvedColor: FolderAccentColor {
        color ?? FolderAccentColor.deterministicDefault(for: id)
    }

    /// Short animal names used when a folder is created with an empty name (#88).
    public static let defaultAnimalNames: [String] = [
        "Fox", "Owl", "Cat", "Bear", "Duck", "Wolf",
        "Deer", "Seal", "Frog", "Hare", "Lynx", "Puma",
        "Swan", "Crab", "Mink", "Wren", "Otter", "Panda",
        "Koala", "Robin", "Finch", "Crane", "Gecko", "Llama"
    ]

    /// Picks a short animal name that does not collide with `existingNames` when possible (#88).
    public static func nextDefaultAnimalName(excluding existingNames: Set<String>) -> String {
        let lowerExisting = Set(existingNames.map { $0.lowercased() })
        let unused = defaultAnimalNames.filter { !lowerExisting.contains($0.lowercased()) }
        if let picked = unused.randomElement() {
            return picked
        }
        return defaultAnimalNames.randomElement() ?? "Fox"
    }
}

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
            return "低電力モード中のため、起動時に暖気するタイルは 0 件です。タイルを右クリックして「バックグラウンド暖気」→「常に暖気」にすると対象になります。"
        case .thermalPressure:
            return "本体が高温のため、起動時の暖気を止めています。"
        case .allTilesOff:
            return "すべてのタイルの暖気がオフのため、起動時に暖気するタイルは 0 件です。"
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
        case .automatic: return "自動（遅いサイトを優先）"
        case .always: return "常に暖気（凍結待機）"
        case .off: return "オフ"
        }
    }

    public var shortLabel: String {
        switch self {
        case .automatic: return "自動"
        case .always: return "常に暖気"
        case .off: return "オフ"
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
