import Foundation

public enum DarkModeStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case dynamic = "Dynamic"
    case filter = "Filter"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .dynamic: return L10n.tr("ダイナミック")
        case .filter: return L10n.tr("フィルター")
        }
    }

    public var description: String {
        switch self {
        case .dynamic:
            return L10n.tr("画像や動画を保護しながら、ページの色を自然に整えます")
        case .filter:
            return L10n.tr("ページ全体に CSS フィルターをまとめてかけます")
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
        case .off: return L10n.tr("オフ")
        case .auto: return L10n.tr("自動")
        case .light: return L10n.tr("ライト")
        case .on: return L10n.tr("ダーク")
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
