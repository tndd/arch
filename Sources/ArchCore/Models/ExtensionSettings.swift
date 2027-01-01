import Foundation

public struct AdBlockSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var blockAds: Bool
    public var blockTrackers: Bool
    public var blockAnnoyances: Bool
    public var disabledDomains: Set<String>
    /// Simple uBlock/ABP-style custom rules (one per line):
    /// - `||ads.example.com^` -> block domain
    /// - `##.ad-banner` -> hide CSS selector
    /// - `example.com##.promo` -> hide CSS selector on specific domain
    /// - `! comment` -> ignored
    public var customFilters: String

    public init(
        isEnabled: Bool = true,
        blockAds: Bool = true,
        blockTrackers: Bool = true,
        blockAnnoyances: Bool = true,
        disabledDomains: Set<String> = [],
        customFilters: String = """
        ! Custom filters (uBlock / ABP style)
        ! Example: ||doubleclick.net^
        ! Example: ##.sponsored-content
        """
    ) {
        self.isEnabled = isEnabled
        self.blockAds = blockAds
        self.blockTrackers = blockTrackers
        self.blockAnnoyances = blockAnnoyances
        self.disabledDomains = disabledDomains
        self.customFilters = customFilters
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, blockAds, blockTrackers, blockAnnoyances, disabledDomains, customFilters
    }

    /// Custom decoder so a state.json written before a field existed (or by a build
    /// that has since dropped a field) still loads, with each missing field falling
    /// back to its default instead of failing the whole state decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AdBlockSettings()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        blockAds = try c.decodeIfPresent(Bool.self, forKey: .blockAds) ?? defaults.blockAds
        blockTrackers = try c.decodeIfPresent(Bool.self, forKey: .blockTrackers) ?? defaults.blockTrackers
        blockAnnoyances = try c.decodeIfPresent(Bool.self, forKey: .blockAnnoyances) ?? defaults.blockAnnoyances
        disabledDomains = try c.decodeIfPresent(Set<String>.self, forKey: .disabledDomains) ?? defaults.disabledDomains
        customFilters = try c.decodeIfPresent(String.self, forKey: .customFilters) ?? defaults.customFilters
    }

    public static func normalizeHost(_ rawHost: String?) -> String {
        guard var clean = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !clean.isEmpty else {
            return ""
        }
        if clean.hasPrefix("www.") {
            clean = String(clean.dropFirst(4))
        }
        while clean.hasSuffix(".") {
            clean.removeLast()
        }
        return clean
    }

    public var normalizedDisabledDomains: [String] {
        Array(
            Set(
                disabledDomains
                    .map { Self.normalizeHost($0) }
                    .filter { !$0.isEmpty && $0.allSatisfy(\.isASCII) }
            )
        ).sorted()
    }

    public func isDomainDisabled(_ rawHost: String?) -> Bool {
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else { return false }
        for disabled in disabledDomains {
            let d = Self.normalizeHost(disabled)
            guard !d.isEmpty else { continue }
            if host == d || host.hasSuffix("." + d) {
                return true
            }
        }
        return false
    }

    public func isActive(forHost host: String?) -> Bool {
        guard isEnabled else { return false }
        let clean = Self.normalizeHost(host)
        guard !clean.isEmpty else { return true }
        return !isDomainDisabled(clean)
    }
}

public enum DarkModeStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case dynamic = "Dynamic"
    case filter = "Filter"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .dynamic: return "ダイナミック"
        case .filter: return "フィルター"
        }
    }

    public var description: String {
        switch self {
        case .dynamic:
            return "画像や動画を保護しながら、ページの色を自然に整えます"
        case .filter:
            return "ページ全体に CSS フィルターをまとめてかけます"
        }
    }
}

public enum DarkModeActivation: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "Off"
    /// macOS の外観に合わせて、ライト配色とダーク配色を切り替える。
    case auto = "Auto"
    /// 白の強さを和らげるライト配色。
    case light = "Light"
    /// 常にダーク配色。
    case on = "On"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .off: return "オフ"
        case .auto: return "自動"
        case .light: return "ライト"
        case .on: return "ダーク"
        }
    }

    /// スイッチがオンのときに選べる配色。
    public static let modes: [DarkModeActivation] = [.auto, .light, .on]

    public var symbolName: String {
        switch self {
        case .off, .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .on: return "moon.fill"
        }
    }

    /// クイック切替（⌘⇧D）で次に選ぶもの。
    public var next: DarkModeActivation {
        switch self {
        case .off: return .auto
        case .auto: return .light
        case .light: return .on
        case .on: return .off
        }
    }

    /// いまの macOS の外観で、ページをダーク配色にするか。ライト配色なら false、オフなら nil。
    public func usesDarkColors(systemIsDark: Bool) -> Bool? {
        switch self {
        case .off: return nil
        case .auto: return systemIsDark
        case .light: return false
        case .on: return true
        }
    }
}

public struct DarkModeSiteConfig: Codable, Equatable, Sendable {
    public var activation: DarkModeActivation {
        didSet { if activation != .off { lastMode = activation } }
    }
    /// 最後に使っていた配色（オフ以外）。スイッチを入れ直したときに戻す。
    public private(set) var lastMode: DarkModeActivation = .auto
    public var strategy: DarkModeStrategy
    /// 50...150 (100 = default)
    public var brightness: Double
    /// 50...150 (100 = default)
    public var contrast: Double
    /// 0...100 (0 = default)
    public var sepia: Double
    /// 0...100 (0 = default)
    public var grayscale: Double
    public var customCSS: String

    /// Backward-compatible convenience: true whenever activation is not `.off`.
    public var isEnabled: Bool {
        get { activation != .off }
        set { if newValue != isEnabled { activation = newValue ? lastMode : .off } }
    }

    /// オン・オフは変えずに、使う配色だけを選ぶ。
    public mutating func selectMode(_ mode: DarkModeActivation) {
        let wasEnabled = isEnabled
        activation = mode
        isEnabled = wasEnabled
    }

    public init(
        activation: DarkModeActivation = .off,
        strategy: DarkModeStrategy = .dynamic,
        brightness: Double = 100,
        contrast: Double = 100,
        sepia: Double = 0,
        grayscale: Double = 0,
        customCSS: String = ""
    ) {
        self.activation = activation
        if activation != .off { lastMode = activation }
        self.strategy = strategy
        self.brightness = brightness
        self.contrast = contrast
        self.sepia = sepia
        self.grayscale = grayscale
        self.customCSS = customCSS
    }

    public init(
        isEnabled: Bool,
        strategy: DarkModeStrategy = .dynamic,
        brightness: Double = 100,
        contrast: Double = 100,
        sepia: Double = 0,
        grayscale: Double = 0,
        customCSS: String = ""
    ) {
        self.init(
            activation: isEnabled ? .on : .off,
            strategy: strategy,
            brightness: brightness,
            contrast: contrast,
            sepia: sepia,
            grayscale: grayscale,
            customCSS: customCSS
        )
    }

    private enum CodingKeys: String, CodingKey {
        case activation, isLight, lastMode, isEnabled, strategy, brightness, contrast, sepia, grayscale, customCSS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedActivation = try c.decodeIfPresent(DarkModeActivation.self, forKey: .activation) {
            let isLight = try c.decodeIfPresent(Bool.self, forKey: .isLight) ?? false
            self.activation = isLight ? .light : decodedActivation
        } else {
            let legacyEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
            self.activation = legacyEnabled ? .on : .off
        }
        // 読めない値でも保存データ全体を失わないよう、文字列から変換する。
        let savedMode = try c.decodeIfPresent(String.self, forKey: .lastMode).flatMap(DarkModeActivation.init(rawValue:))
        if activation != .off {
            lastMode = activation
        } else if let savedMode, savedMode != .off {
            lastMode = savedMode
        }
        self.strategy = try c.decodeIfPresent(DarkModeStrategy.self, forKey: .strategy) ?? .dynamic
        self.brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 100
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 100
        self.sepia = try c.decodeIfPresent(Double.self, forKey: .sepia) ?? 0
        self.grayscale = try c.decodeIfPresent(Double.self, forKey: .grayscale) ?? 0
        self.customCSS = try c.decodeIfPresent(String.self, forKey: .customCSS) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // ライト配色を知らない古い版は、未知の値があると保存データ全体を読めなくなる。
        // 既知の値で書き、ライト配色かどうかは別の項目に分ける。
        try c.encode(activation == .light ? .on : activation, forKey: .activation)
        try c.encode(activation == .light, forKey: .isLight)
        try c.encode(lastMode, forKey: .lastMode)
        try c.encode(activation != .off, forKey: .isEnabled)
        try c.encode(strategy, forKey: .strategy)
        try c.encode(brightness, forKey: .brightness)
        try c.encode(contrast, forKey: .contrast)
        try c.encode(sepia, forKey: .sepia)
        try c.encode(grayscale, forKey: .grayscale)
        try c.encode(customCSS, forKey: .customCSS)
    }
}

/// 全体の設定と、サイトごとの例外。オン・オフと色調は別々に持つ。
/// そのため、サイトだけオフにしても色調は全体の変更に追従し、色調だけを専用にもできる。
public struct DarkModeSettings: Codable, Equatable, Sendable {
    public var global: DarkModeSiteConfig
    /// そのサイトだけで使う配色と色調。オン・オフは `siteStates` が決める。
    public var siteOverrides: [String: DarkModeSiteConfig]
    /// 全体のスイッチと異なるオン・オフ。
    public var siteStates: [String: Bool]

    public init(
        global: DarkModeSiteConfig = DarkModeSiteConfig(isEnabled: false),
        siteOverrides: [String: DarkModeSiteConfig] = [:],
        siteStates: [String: Bool] = [:]
    ) {
        self.global = global
        self.siteOverrides = siteOverrides
        self.siteStates = siteStates
    }

    private enum CodingKeys: String, CodingKey {
        case global, siteOverrides, siteStates
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing
    /// the whole state decode (see `AdBlockSettings`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DarkModeSettings()
        global = try c.decodeIfPresent(DarkModeSiteConfig.self, forKey: .global) ?? defaults.global
        siteOverrides = try c.decodeIfPresent([String: DarkModeSiteConfig].self, forKey: .siteOverrides) ?? defaults.siteOverrides
        // 以前はオン・オフも siteOverrides に含めていた。全体と違うものを引き継ぐ。
        let isGlobalEnabled = global.isEnabled
        siteStates = try c.decodeIfPresent([String: Bool].self, forKey: .siteStates)
            ?? siteOverrides.mapValues(\.isEnabled).filter { $0.value != isGlobalEnabled }
    }

    public func effectiveConfig(forHost host: String?) -> DarkModeSiteConfig {
        guard let host = host?.lowercased(), !host.isEmpty else { return global }
        var config = siteOverrides[host] ?? global
        config.isEnabled = siteStates[host] ?? global.isEnabled
        return config
    }

    /// 全体と異なる設定を持つサイト。
    public var configuredHosts: [String] {
        Set(siteOverrides.keys).union(siteStates.keys).sorted()
    }

    /// このサイトだけのオン・オフ。全体と同じになるなら例外として残さない。
    public mutating func setEnabled(_ isEnabled: Bool, forHost host: String) {
        siteStates[host.lowercased()] = isEnabled == global.isEnabled ? nil : isEnabled
    }

    public mutating func removeSite(_ host: String) {
        siteOverrides.removeValue(forKey: host)
        siteStates.removeValue(forKey: host)
    }

    public func hasOverride(forHost host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return siteOverrides[host] != nil
    }

    /// 全体とは別の設定（色調かオン・オフ）を持つか。
    public func hasSiteRule(forHost host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return siteOverrides[host] != nil || siteStates[host] != nil
    }
}

public enum TranslationBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case prompt = "Ask"
    case iconOnly = "Icon Only"
    case autoTranslate = "Auto-Translate"
    case off = "Off"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .prompt: return "ポップオーバーで確認する"
        case .iconOnly: return "アイコンのみ表示"
        case .autoTranslate: return "自動で翻訳する"
        case .off: return "オフ"
        }
    }

    public var summary: String {
        switch self {
        case .prompt: return "外国語ページを開いたとき URL バーに翻訳アイコンを表示し、翻訳するか確認します。"
        case .iconOnly: return "ポップオーバーを自動で開かず、URL バーの翻訳アイコンを一回光らせてお知らせします。"
        case .autoTranslate: return "外国語ページの読み込み後にオンデバイスで自動翻訳します。"
        case .off: return "自動の言語検出を無効にします（⌘⌥T による手動翻訳は引き続き利用できます）。"
        }
    }
}

public enum SiteTranslationRule: Equatable, Sendable {
    case inheritDefault
    case alwaysTranslate
    case neverTranslate
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public var targetLanguage: String
    public var behavior: TranslationBehavior
    public var alwaysTranslateDomains: Set<String>
    public var neverTranslateDomains: Set<String>
    /// Tracks one-time migration from the legacy `.prompt` default to `.iconOnly` (#87)
    /// so existing users stop receiving auto-popups while explicit `.prompt` choices persist.
    public var didMigratePromptDefault: Bool

    public init(
        targetLanguage: String = "ja",
        behavior: TranslationBehavior = .iconOnly,
        alwaysTranslateDomains: Set<String> = [],
        neverTranslateDomains: Set<String> = [],
        didMigratePromptDefault: Bool = true
    ) {
        self.targetLanguage = targetLanguage
        self.behavior = behavior
        self.alwaysTranslateDomains = alwaysTranslateDomains
        self.neverTranslateDomains = neverTranslateDomains
        self.didMigratePromptDefault = didMigratePromptDefault
    }

    private enum CodingKeys: String, CodingKey {
        case targetLanguage, behavior, alwaysTranslateDomains, neverTranslateDomains, didMigratePromptDefault
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing
    /// the whole state decode (see `AdBlockSettings`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TranslationSettings()
        targetLanguage = try c.decodeIfPresent(String.self, forKey: .targetLanguage) ?? defaults.targetLanguage
        let decodedMigrated = try c.decodeIfPresent(Bool.self, forKey: .didMigratePromptDefault) ?? false
        let decodedBehavior = try c.decodeIfPresent(TranslationBehavior.self, forKey: .behavior) ?? defaults.behavior
        if !decodedMigrated && decodedBehavior == .prompt {
            behavior = .iconOnly
        } else {
            behavior = decodedBehavior
        }
        didMigratePromptDefault = true
        alwaysTranslateDomains = try c.decodeIfPresent(Set<String>.self, forKey: .alwaysTranslateDomains) ?? defaults.alwaysTranslateDomains
        neverTranslateDomains = try c.decodeIfPresent(Set<String>.self, forKey: .neverTranslateDomains) ?? defaults.neverTranslateDomains
    }

    public func rule(forHost rawHost: String?) -> SiteTranslationRule {
        guard let host = rawHost?.lowercased(), !host.isEmpty else { return .inheritDefault }
        if alwaysTranslateDomains.contains(host) { return .alwaysTranslate }
        if neverTranslateDomains.contains(host) { return .neverTranslate }
        return .inheritDefault
    }

    public mutating func setRule(_ rule: SiteTranslationRule, forHost rawHost: String) {
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return }
        alwaysTranslateDomains.remove(host)
        neverTranslateDomains.remove(host)
        switch rule {
        case .inheritDefault:
            break
        case .alwaysTranslate:
            alwaysTranslateDomains.insert(host)
        case .neverTranslate:
            neverTranslateDomains.insert(host)
        }
    }

    public func effectiveBehavior(forHost host: String?) -> TranslationBehavior {
        switch rule(forHost: host) {
        case .alwaysTranslate:
            return .autoTranslate
        case .neverTranslate:
            return .off
        case .inheritDefault:
            return behavior
        }
    }
}

public enum UIFontWeightPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "Light"
    case medium = "Medium"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "ライト"
        case .medium: return "ミディアム (標準)"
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
        case .system: return "システム標準"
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
        case .hudWindow: return "HUD ウィンドウ（高透過）"
        case .popover: return "ポップオーバー"
        case .menu: return "メニュー"
        case .underWindowBackground: return "ウィンドウ背景"
        case .sidebar: return "サイドバー（標準）"
        case .headerView: return "ヘッダー"
        case .fullScreenUI: return "フルスクリーン UI"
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
        self.calibrationVersion = calibrationVersion
        self.legacyTranslationTargetLanguage = nil
    }

    private enum CodingKeys: String, CodingKey {
        case sidebarFontSize, uiScale, favoriteColumns, bezelThickness, defaultPageZoom, useOverlayScrollbars
        case uiFontFamily, uiFontWeight, webFontRendering, webFontFamily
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
        try c.encode(calibrationVersion, forKey: .calibrationVersion)
    }
}

public struct PowerSettings: Codable, Equatable, Sendable {
    /// Automatically unload WKWebViews of background tabs that have been idle past `idleSleepMinutes`.
    public var autoSleepIdleTabs: Bool
    /// Minutes of inactivity before a background tab's WebView is put to sleep (default 20 min).
    public var idleSleepMinutes: Int
    /// Suspend HTML5 media playback when switching away from a tab (off by default so background music keeps playing).
    public var pauseMediaInBackgroundTabs: Bool
    /// Immediately sleep background tabs belonging to hidden Spaces when switching Spaces.
    public var sleepHiddenSpacesOnSwitch: Bool
    /// Quit Arch automatically when the Mac goes to sleep, so no WebContent stays resident across sleep / DarkWake cycles.
    /// State is saved through the normal termination path and tabs restore on next launch.
    /// Opt-in: to the user an automatic quit looks like a crash.
    public var quitOnSystemSleep: Bool
    /// Record the whole-browser behavior log ("strong history": navigations, tab/space
    /// lifecycle, audio and power decisions, app milestones) as local append-only JSONL,
    /// so what each tab did can be reconstructed by time afterwards. Local only, never sent.
    public var behaviorLogEnabled: Bool
    /// Prewarm unloaded Favorite grid tabs a few at a time in the background after launch/space switch
    /// so clicking a favorite tile opens immediately like Arc. Skipped in macOS Low Power Mode.
    public var prewarmFavoriteTabs: Bool
    /// Warm-and-Freeze (#162): 暖気・ハイドレーション完了直後に未選択タイルを WebKit `_suspendPage:` で
    /// 完全凍結し、CPU 起床ゼロの超省電力状態のまま即座に復帰できるようにする。
    public var freezePrewarmedFavorites: Bool
    /// ホバー予測プリウォーム (#162): 未読み込みのタイルにカーソルを一定時間乗せた瞬間に先読みを開始する。
    public var hoverPrewarmFavorites: Bool
    /// Keep loaded Favorite grid tabs exempt from automatic idle sleep (manual sleep & Cmd+W still work).
    public var excludeFavoritesFromIdleSleep: Bool
    /// Automatically step up non-intrusive power saving (animation freeze, tile retention reduction,
    /// narrower prewarm & hidden-view caps) on battery power, Low Power Mode, or thermal pressure,
    /// while preserving full responsiveness on AC power.
    public var adaptiveBatteryPowerSaving: Bool

    public static let idleMinuteOptions: [Int] = [5, 10, 15, 20, 30, 60]

    public init(
        autoSleepIdleTabs: Bool = true,
        idleSleepMinutes: Int = 20,
        pauseMediaInBackgroundTabs: Bool = false,
        sleepHiddenSpacesOnSwitch: Bool = false,
        quitOnSystemSleep: Bool = false,
        behaviorLogEnabled: Bool = true,
        prewarmFavoriteTabs: Bool = true,
        freezePrewarmedFavorites: Bool = true,
        hoverPrewarmFavorites: Bool = true,
        excludeFavoritesFromIdleSleep: Bool = true,
        adaptiveBatteryPowerSaving: Bool = true
    ) {
        self.autoSleepIdleTabs = autoSleepIdleTabs
        self.idleSleepMinutes = idleSleepMinutes
        self.pauseMediaInBackgroundTabs = pauseMediaInBackgroundTabs
        self.sleepHiddenSpacesOnSwitch = sleepHiddenSpacesOnSwitch
        self.quitOnSystemSleep = quitOnSystemSleep
        self.behaviorLogEnabled = behaviorLogEnabled
        self.prewarmFavoriteTabs = prewarmFavoriteTabs
        self.freezePrewarmedFavorites = freezePrewarmedFavorites
        self.hoverPrewarmFavorites = hoverPrewarmFavorites
        self.excludeFavoritesFromIdleSleep = excludeFavoritesFromIdleSleep
        self.adaptiveBatteryPowerSaving = adaptiveBatteryPowerSaving
    }

    private enum CodingKeys: String, CodingKey {
        case autoSleepIdleTabs, idleSleepMinutes, pauseMediaInBackgroundTabs, sleepHiddenSpacesOnSwitch, behaviorLogEnabled, prewarmFavoriteTabs, freezePrewarmedFavorites, hoverPrewarmFavorites, excludeFavoritesFromIdleSleep, adaptiveBatteryPowerSaving
        // 旧キー `quitOnSystemSleep` は既定オンのまま全利用者の state.json に保存されているため読まない。
        case quitOnSystemSleep = "quitOnSystemSleepOptIn"
    }

    /// Custom decoder so state.json files written before a field existed still load,
    /// with each missing field falling back to its default instead of failing the whole decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoSleepIdleTabs = try c.decodeIfPresent(Bool.self, forKey: .autoSleepIdleTabs) ?? true
        idleSleepMinutes = try c.decodeIfPresent(Int.self, forKey: .idleSleepMinutes) ?? 20
        pauseMediaInBackgroundTabs = try c.decodeIfPresent(Bool.self, forKey: .pauseMediaInBackgroundTabs) ?? false
        sleepHiddenSpacesOnSwitch = try c.decodeIfPresent(Bool.self, forKey: .sleepHiddenSpacesOnSwitch) ?? false
        quitOnSystemSleep = try c.decodeIfPresent(Bool.self, forKey: .quitOnSystemSleep) ?? false
        behaviorLogEnabled = try c.decodeIfPresent(Bool.self, forKey: .behaviorLogEnabled) ?? true
        prewarmFavoriteTabs = try c.decodeIfPresent(Bool.self, forKey: .prewarmFavoriteTabs) ?? true
        freezePrewarmedFavorites = try c.decodeIfPresent(Bool.self, forKey: .freezePrewarmedFavorites) ?? true
        hoverPrewarmFavorites = try c.decodeIfPresent(Bool.self, forKey: .hoverPrewarmFavorites) ?? true
        excludeFavoritesFromIdleSleep = try c.decodeIfPresent(Bool.self, forKey: .excludeFavoritesFromIdleSleep) ?? true
        adaptiveBatteryPowerSaving = try c.decodeIfPresent(Bool.self, forKey: .adaptiveBatteryPowerSaving) ?? true
    }
}

public enum InactiveSchedulingPolicyOption: Int, Codable, CaseIterable, Identifiable, Sendable {
    case suspend = 0
    case throttle = 1
    case none = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .suspend: return "サスペンド（最大省電力・SPA注意）"
        case .throttle: return "スロットル（推奨・バランス）"
        case .none: return "なし（フルスピード維持）"
        }
    }
}

/// Feature flags for isolated experimental WebKit Private SPI optimizations & debug HUDs.
/// Every toggle is guarded at runtime by `WebKitSPI` (`responds(to:)` + ABI check + Crash-Loop Safe Mode).
public struct ExperimentalEngineSettings: Codable, Equatable, Sendable {
    /// Master kill-switch for all Private SPI calls.
    public var masterSPIEnabled: Bool
    /// `_setHiddenPageDOMTimerThrottlingAutoIncreases:` (escalates background JS timer throttling over time).
    public var enableEscalatingTimerThrottling: Bool
    /// `WKPreferences.inactiveSchedulingPolicy` (0=None, 1=Throttle, 2=Suspend).
    public var inactiveSchedulingPolicy: InactiveSchedulingPolicyOption
    /// `_WKFeature`: `ShouldTakeNearSuspendedAssertions` (RunningBoard background process throttling).
    public var enableNearSuspendedAssertions: Bool
    /// `_WKFeature`: `ForceWebGLUsesLowPower` (forces low-power GPU path for WebGL).
    public var enableLowPowerWebGL: Bool
    /// `_setAggressiveTileRetentionEnabled:(false)` (reduces off-viewport tile VRAM retention).
    public var disableAggressiveTileRetention: Bool
    /// `_pauseAllAnimationsWithCompletionHandler:` / `_playAllAnimationsWithCompletionHandler:` on tab backgrounding.
    public var enableBackgroundAnimationFreeze: Bool
    /// Opt-in: `_suspendPage:` / `_resumePage:` BFCache-style deep page freeze when switching tabs.
    public var enableDeepPageSuspend: Bool
    /// `_WKFeature`: `PreferPageRenderingUpdatesNear60FPSEnabled` (true = 60fps power saving, false = 120Hz ProMotion).
    public var prefer60FPS: Bool
    /// `_setResourceUsageOverlayVisible:` (WebKit built-in live CPU/Memory/FPS HUD overlay).
    public var showResourceUsageOverlay: Bool
    /// `_setCompositingBordersVisible:` + `_setCompositingRepaintCountersVisible:` (CoreAnimation tile & repaint HUD).
    public var showCompositingBorders: Bool
    /// `WKWebView.isInspectable` (exposes WebViews in Safari's Develop menu for debugging DOM/Network/Console).
    public var enableWebInspector: Bool

    public init(
        masterSPIEnabled: Bool = true,
        enableEscalatingTimerThrottling: Bool = true,
        inactiveSchedulingPolicy: InactiveSchedulingPolicyOption = .throttle,
        enableNearSuspendedAssertions: Bool = false,
        enableLowPowerWebGL: Bool = true,
        disableAggressiveTileRetention: Bool = false,
        enableBackgroundAnimationFreeze: Bool = false,
        enableDeepPageSuspend: Bool = false,
        prefer60FPS: Bool = true,
        showResourceUsageOverlay: Bool = false,
        showCompositingBorders: Bool = false,
        enableWebInspector: Bool = false
    ) {
        self.masterSPIEnabled = masterSPIEnabled
        self.enableEscalatingTimerThrottling = enableEscalatingTimerThrottling
        self.inactiveSchedulingPolicy = inactiveSchedulingPolicy
        self.enableNearSuspendedAssertions = enableNearSuspendedAssertions
        self.enableLowPowerWebGL = enableLowPowerWebGL
        self.disableAggressiveTileRetention = disableAggressiveTileRetention
        self.enableBackgroundAnimationFreeze = enableBackgroundAnimationFreeze
        self.enableDeepPageSuspend = enableDeepPageSuspend
        self.prefer60FPS = prefer60FPS
        self.showResourceUsageOverlay = showResourceUsageOverlay
        self.showCompositingBorders = showCompositingBorders
        self.enableWebInspector = enableWebInspector
    }

    private enum CodingKeys: String, CodingKey {
        case masterSPIEnabled, enableEscalatingTimerThrottling, inactiveSchedulingPolicy
        case enableNearSuspendedAssertions, enableLowPowerWebGL, disableAggressiveTileRetention
        case enableBackgroundAnimationFreeze, enableDeepPageSuspend, prefer60FPS
        case showResourceUsageOverlay, showCompositingBorders, enableWebInspector
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing the
    /// whole state decode. This is the struct whose synthesized decoder caused
    /// Issue #38: dropping `enableInvisibleAutoplayBlock` made every state.json
    /// written by the new build unreadable to the old build (and any future field
    /// removal would have done the same in the other direction).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ExperimentalEngineSettings()
        masterSPIEnabled = try c.decodeIfPresent(Bool.self, forKey: .masterSPIEnabled) ?? defaults.masterSPIEnabled
        enableEscalatingTimerThrottling = try c.decodeIfPresent(Bool.self, forKey: .enableEscalatingTimerThrottling) ?? defaults.enableEscalatingTimerThrottling
        inactiveSchedulingPolicy = try c.decodeIfPresent(InactiveSchedulingPolicyOption.self, forKey: .inactiveSchedulingPolicy) ?? defaults.inactiveSchedulingPolicy
        enableNearSuspendedAssertions = try c.decodeIfPresent(Bool.self, forKey: .enableNearSuspendedAssertions) ?? defaults.enableNearSuspendedAssertions
        enableLowPowerWebGL = try c.decodeIfPresent(Bool.self, forKey: .enableLowPowerWebGL) ?? defaults.enableLowPowerWebGL
        disableAggressiveTileRetention = try c.decodeIfPresent(Bool.self, forKey: .disableAggressiveTileRetention) ?? defaults.disableAggressiveTileRetention
        enableBackgroundAnimationFreeze = try c.decodeIfPresent(Bool.self, forKey: .enableBackgroundAnimationFreeze) ?? defaults.enableBackgroundAnimationFreeze
        enableDeepPageSuspend = try c.decodeIfPresent(Bool.self, forKey: .enableDeepPageSuspend) ?? defaults.enableDeepPageSuspend
        prefer60FPS = try c.decodeIfPresent(Bool.self, forKey: .prefer60FPS) ?? defaults.prefer60FPS
        showResourceUsageOverlay = try c.decodeIfPresent(Bool.self, forKey: .showResourceUsageOverlay) ?? defaults.showResourceUsageOverlay
        showCompositingBorders = try c.decodeIfPresent(Bool.self, forKey: .showCompositingBorders) ?? defaults.showCompositingBorders
        enableWebInspector = try c.decodeIfPresent(Bool.self, forKey: .enableWebInspector) ?? defaults.enableWebInspector
    }
}

public struct BitwardenSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// Optional explicit path to `bw` CLI binary (empty = auto-detect Homebrew/PATH).
    public var cliPath: String
    /// Vault server URL (default official Bitwarden cloud; also supports Vaultwarden self-hosted URLs).
    public var serverURL: String
    /// Intercept `navigator.credentials.get/create` to sign & save Passkeys with Bitwarden Vault + Touch ID.
    public var enablePasskeyBridge: Bool
    /// Offer to save newly submitted username/password forms into Bitwarden.
    public var promptToSavePasswords: Bool
    /// Require Touch ID (or macOS user authentication) before unlocking saved session or signing a Passkey.
    public var requireTouchIDForPasskeys: Bool
    /// Store `BW_SESSION` token in macOS Keychain for fast Touch ID unlock across restarts.
    public var rememberSessionInKeychain: Bool

    public init(
        isEnabled: Bool = true,
        cliPath: String = "",
        serverURL: String = "https://vault.bitwarden.com",
        enablePasskeyBridge: Bool = true,
        promptToSavePasswords: Bool = true,
        requireTouchIDForPasskeys: Bool = true,
        rememberSessionInKeychain: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.cliPath = cliPath
        self.serverURL = serverURL
        self.enablePasskeyBridge = enablePasskeyBridge
        self.promptToSavePasswords = promptToSavePasswords
        self.requireTouchIDForPasskeys = requireTouchIDForPasskeys
        self.rememberSessionInKeychain = rememberSessionInKeychain
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, cliPath, serverURL, enablePasskeyBridge
        case promptToSavePasswords, requireTouchIDForPasskeys, rememberSessionInKeychain
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing
    /// the whole state decode (see `AdBlockSettings`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BitwardenSettings()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        cliPath = try c.decodeIfPresent(String.self, forKey: .cliPath) ?? defaults.cliPath
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? defaults.serverURL
        enablePasskeyBridge = try c.decodeIfPresent(Bool.self, forKey: .enablePasskeyBridge) ?? defaults.enablePasskeyBridge
        promptToSavePasswords = try c.decodeIfPresent(Bool.self, forKey: .promptToSavePasswords) ?? defaults.promptToSavePasswords
        requireTouchIDForPasskeys = try c.decodeIfPresent(Bool.self, forKey: .requireTouchIDForPasskeys) ?? defaults.requireTouchIDForPasskeys
        rememberSessionInKeychain = try c.decodeIfPresent(Bool.self, forKey: .rememberSessionInKeychain) ?? defaults.rememberSessionInKeychain
    }
}




