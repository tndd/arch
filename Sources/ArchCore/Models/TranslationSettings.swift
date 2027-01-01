import Foundation

public enum TranslationBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    case prompt = "Ask"
    case iconOnly = "Icon Only"
    case autoTranslate = "Auto-Translate"
    case off = "Off"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .prompt: return L10n.tr("ポップオーバーで確認する")
        case .iconOnly: return L10n.tr("アイコンのみ表示")
        case .autoTranslate: return L10n.tr("自動で翻訳する")
        case .off: return L10n.tr("オフ")
        }
    }

    public var summary: String {
        switch self {
        case .prompt: return L10n.tr("外国語ページを開いたとき URL バーに翻訳アイコンを表示し、翻訳するか確認します。")
        case .iconOnly: return L10n.tr("ポップオーバーを自動で開かず、URL バーの翻訳アイコンを一回光らせてお知らせします。")
        case .autoTranslate: return L10n.tr("外国語ページの読み込み後にオンデバイスで自動翻訳します。")
        case .off: return L10n.tr("自動の言語検出を無効にします（⌘⌥T による手動翻訳は引き続き利用できます）。")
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
