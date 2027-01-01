import Foundation
import SwiftUI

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
