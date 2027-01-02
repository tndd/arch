import Foundation
import SwiftUI

public enum UIFontWeightPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "Light"
    case medium = "Medium"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return L10n.tr("ライト")
        case .medium: return L10n.tr("ミディアム (標準)")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case Self.light.rawValue:
            self = .light
        default:
            // Migrate legacy "Regular" (Zen/Arc) and unknown values to .medium.
            self = .medium
        }
    }

    public enum Role: Sendable {
        case body
        case emphasis
        case label
        case heavy
    }
}

public enum WebFontRenderingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "System"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("システム標準")
        }
    }

    public init(from decoder: Decoder) throws {
        // Migrate any legacy value (e.g. "Crisp") to .system.
        _ = try? decoder.singleValueContainer().decode(String.self)
        self = .system
    }
}

public struct WebFontConfig: Equatable, Sendable {
    public var rendering: WebFontRenderingMode
    public var fontFamily: String

    public init(rendering: WebFontRenderingMode = .system, fontFamily: String = "") {
        self.rendering = rendering
        self.fontFamily = fontFamily
    }

    public var needsInjection: Bool {
        !fontFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public enum SidebarBlurMaterial: String, Codable, CaseIterable, Identifiable, Sendable {
    case hudWindow
    case popover
    case menu
    case underWindowBackground
    case sidebar
    case headerView
    case fullScreenUI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hudWindow: return L10n.tr("HUD ウィンドウ（高透過）")
        case .popover: return L10n.tr("ポップオーバー")
        case .menu: return L10n.tr("メニュー")
        case .underWindowBackground: return L10n.tr("ウィンドウ背景")
        case .sidebar: return L10n.tr("サイドバー（標準）")
        case .headerView: return L10n.tr("ヘッダー")
        case .fullScreenUI: return L10n.tr("フルスクリーン UI")
        }
    }
}

public struct AppearanceSettings: Codable, Equatable, Sendable {
    public static let currentCalibrationVersion = 2
    public static let systemFontIdentifier = ""
    public static let roundedSystemFontIdentifier = "__system_rounded__"
    public static let webSystemFontIdentifier = "__web_system__"

    /// Sidebar tab/folder label font size in points (default 15.0pt, range 11...20).
    public var sidebarFontSize: Double
    /// Global sidebar UI density/size multiplier (1.0 = 100% calibrated to previous 120% look).
    public var uiScale: Double
    /// Number of columns in the Favorites tile grid (2, 3, or 4).
    public var favoriteColumns: Int
    /// Outer bezel thickness around the web canvas in points (default 6pt).
    public var bezelThickness: Double
    /// Default web page zoom factor (1.0 = 100%, range 0.5...3.0).
    public var defaultPageZoom: Double
    /// Use floating overlay scrollbars instead of dedicated scrollbar lanes on web pages.
    public var useOverlayScrollbars: Bool
    /// Browser UI font family name (`""` = macOS System SF Pro, `"__system_rounded__"` = SF Pro Rounded, or any installed font family).
    public var uiFontFamily: String
    /// Browser UI font weight preset (`.light` or `.medium`, default `.medium`).
    public var uiFontWeight: UIFontWeightPreference
    /// Web page font rendering mode (system standard).
    public var webFontRendering: WebFontRenderingMode
    /// Optional web page font family override (`""` = Site Default, `"__web_system__"` = System SF Pro, or any installed font family).
    public var webFontFamily: String
    /// タブを閉じたときなどの演出の強さ。
    public var delightLevel: DelightLevel
    /// 演出に合わせて効果音を鳴らす。
    public var isDelightSoundEnabled: Bool
    /// Tracks UI scale calibration migrations so old saved states automatically adopt the new 100% baseline.
    public var calibrationVersion: Int
    /// Decoded only from legacy `state.json` files that predated `TranslationSettings`.
    internal var legacyTranslationTargetLanguage: String?

    public var webFontConfig: WebFontConfig {
        WebFontConfig(rendering: webFontRendering, fontFamily: webFontFamily)
    }

    public init(
        sidebarFontSize: Double = 15.0,
        uiScale: Double = 1.0,
        favoriteColumns: Int = 2,
        bezelThickness: Double = 6.0,
        defaultPageZoom: Double = 1.0,
        useOverlayScrollbars: Bool = true,
        uiFontFamily: String = AppearanceSettings.systemFontIdentifier,
        uiFontWeight: UIFontWeightPreference = .medium,
        webFontRendering: WebFontRenderingMode = .system,
        webFontFamily: String = "",
        delightLevel: DelightLevel = .full,
        isDelightSoundEnabled: Bool = true,
        calibrationVersion: Int = AppearanceSettings.currentCalibrationVersion
    ) {
        self.sidebarFontSize = sidebarFontSize
        self.uiScale = uiScale
        self.favoriteColumns = favoriteColumns
        self.bezelThickness = bezelThickness
        self.defaultPageZoom = defaultPageZoom
        self.useOverlayScrollbars = useOverlayScrollbars
        self.uiFontFamily = uiFontFamily
        self.uiFontWeight = uiFontWeight
        self.webFontRendering = webFontRendering
        self.webFontFamily = webFontFamily
        self.delightLevel = delightLevel
        self.isDelightSoundEnabled = isDelightSoundEnabled
        self.calibrationVersion = calibrationVersion
        self.legacyTranslationTargetLanguage = nil
    }

    private enum CodingKeys: String, CodingKey {
        case sidebarFontSize, uiScale, favoriteColumns, bezelThickness, defaultPageZoom, useOverlayScrollbars
        case uiFontFamily, uiFontWeight, webFontRendering, webFontFamily
        case delightLevel, isDelightSoundEnabled
        case translationTargetLanguage, calibrationVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let savedVersion = try c.decodeIfPresent(Int.self, forKey: .calibrationVersion) ?? 1
        let decodedFont = try c.decodeIfPresent(Double.self, forKey: .sidebarFontSize) ?? 15.0
        let decodedScale = try c.decodeIfPresent(Double.self, forKey: .uiScale) ?? 1.0

        if savedVersion < Self.currentCalibrationVersion {
            // Migrate legacy saved scale so the previous 120% feel becomes the new 100% baseline
            // and adopt the new 15pt default sidebar font size.
            let migratedScale = abs(decodedScale - 1.2) < 0.05 ? 1.0 : max(0.75, min(1.30, (decodedScale / 1.2 * 20).rounded() / 20))
            self.uiScale = migratedScale
            self.sidebarFontSize = decodedFont <= 14.5 ? 15.0 : decodedFont
        } else {
            self.uiScale = decodedScale
            self.sidebarFontSize = decodedFont
        }

        self.favoriteColumns = try c.decodeIfPresent(Int.self, forKey: .favoriteColumns) ?? 2
        self.bezelThickness = try c.decodeIfPresent(Double.self, forKey: .bezelThickness) ?? 6.0
        self.defaultPageZoom = try c.decodeIfPresent(Double.self, forKey: .defaultPageZoom) ?? 1.0
        self.useOverlayScrollbars = try c.decodeIfPresent(Bool.self, forKey: .useOverlayScrollbars) ?? true
        self.uiFontFamily = try c.decodeIfPresent(String.self, forKey: .uiFontFamily) ?? Self.systemFontIdentifier
        self.uiFontWeight = try c.decodeIfPresent(UIFontWeightPreference.self, forKey: .uiFontWeight) ?? .medium
        self.webFontRendering = .system
        self.webFontFamily = try c.decodeIfPresent(String.self, forKey: .webFontFamily) ?? ""
        // 知らない値でも、設定全体の読み込みは失敗させない。
        self.delightLevel = (try? c.decodeIfPresent(DelightLevel.self, forKey: .delightLevel)) ?? .full
        self.isDelightSoundEnabled = try c.decodeIfPresent(Bool.self, forKey: .isDelightSoundEnabled) ?? true
        self.legacyTranslationTargetLanguage = try c.decodeIfPresent(String.self, forKey: .translationTargetLanguage)
        self.calibrationVersion = Self.currentCalibrationVersion
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sidebarFontSize, forKey: .sidebarFontSize)
        try c.encode(uiScale, forKey: .uiScale)
        try c.encode(favoriteColumns, forKey: .favoriteColumns)
        try c.encode(bezelThickness, forKey: .bezelThickness)
        try c.encode(defaultPageZoom, forKey: .defaultPageZoom)
        try c.encode(useOverlayScrollbars, forKey: .useOverlayScrollbars)
        try c.encode(uiFontFamily, forKey: .uiFontFamily)
        try c.encode(uiFontWeight, forKey: .uiFontWeight)
        try c.encode(webFontRendering, forKey: .webFontRendering)
        try c.encode(webFontFamily, forKey: .webFontFamily)
        try c.encode(delightLevel, forKey: .delightLevel)
        try c.encode(isDelightSoundEnabled, forKey: .isDelightSoundEnabled)
        try c.encode(calibrationVersion, forKey: .calibrationVersion)
    }
}
