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

    internal func mixed(with other: RGBAColor, weight: Double) -> RGBAColor {
        func lerp(_ from: Double, _ to: Double) -> Double { from + (to - from) * weight }
        return RGBAColor(
            red: lerp(red, other.red), green: lerp(green, other.green),
            blue: lerp(blue, other.blue), alpha: lerp(alpha, other.alpha)
        )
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
