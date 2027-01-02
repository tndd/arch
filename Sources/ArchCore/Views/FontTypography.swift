import AppKit
import SwiftUI

public extension UIFontWeightPreference {
    func swiftUIWeight(for role: Role) -> Font.Weight {
        switch self {
        case .light:
            switch role {
            case .body: return .light
            case .emphasis: return .regular
            case .label: return .regular
            case .heavy: return .medium
            }
        case .medium:
            switch role {
            case .body: return .regular
            case .emphasis: return .medium
            case .label: return .semibold
            case .heavy: return .bold
            }
        }
    }

    func nsFontWeight(for role: Role) -> NSFont.Weight {
        switch swiftUIWeight(for: role) {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        default: return .regular
        }
    }
}

public extension AppearanceSettings {
    /// Resolves a SwiftUI text `Font` honoring the user's chosen UI font family and weight preset.
    func uiFont(size: CGFloat, role: UIFontWeightPreference.Role = .body) -> Font {
        let weight = uiFontWeight.swiftUIWeight(for: role)
        let family = uiFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)

        if family.isEmpty {
            return .system(size: size, weight: weight, design: .default)
        }
        if family == Self.roundedSystemFontIdentifier {
            return .system(size: size, weight: weight, design: .rounded)
        }

        let nsWeight = uiFontWeight.nsFontWeight(for: role)
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [NSFontDescriptor.TraitKey.weight: nsWeight]
        ])
        if let nsFont = NSFont(descriptor: descriptor, size: size) {
            return Font(nsFont)
        }
        return .custom(family, size: size).weight(weight)
    }

    /// `uiFont` と同じ書体を、SwiftUI の外で描くときに使う。
    internal func uiNSFont(size: CGFloat, role: UIFontWeightPreference.Role = .body) -> NSFont {
        let weight = uiFontWeight.nsFontWeight(for: role)
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        let family = uiFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        if family.isEmpty { return system }
        if family == Self.roundedSystemFontIdentifier {
            return system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        }
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    /// Resolves an SF Symbol `Font` that stays on the system symbol font while honoring the chosen weight preset.
    func uiSymbolFont(size: CGFloat, role: UIFontWeightPreference.Role = .body) -> Font {
        .system(size: size, weight: uiFontWeight.swiftUIWeight(for: role))
    }

    /// Curated font presets that are installed on this macOS machine, followed by all remaining families.
    static let curatedFontFamilyNames: [String] = [
        "Hiragino Sans",
        "Hiragino Kaku Gothic ProN",
        "YuGothic",
        "Helvetica Neue",
        "Inter",
        "Avenir Next",
        "BIZ UDPGothic",
        "Noto Sans JP"
    ]

    static func installedFontFamilies() -> (curated: [String], others: [String]) {
        let all = Set(NSFontManager.shared.availableFontFamilies)
        let curated = curatedFontFamilyNames.filter { all.contains($0) }
        let curatedSet = Set(curated)
        let others = all
            .filter { !curatedSet.contains($0) && !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return (curated, others)
    }
}
