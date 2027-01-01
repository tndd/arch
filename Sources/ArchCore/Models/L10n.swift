import Foundation

/// Centralized localization lookup backed by `Resources/Localizable.xcstrings` and
/// SwiftPM-bundled `ja.lproj` / `en.lproj` `Localizable.strings` tables (#85).
public enum L10n {
    /// Looks up a localized string for `key` from `ArchCore`'s resource bundle.
    /// Pass `locale` (e.g. `"ja"` or `"en"`) to query a specific localization table explicitly.
    public static func string(_ key: String, locale: String? = nil) -> String {
        if let locale,
           let path = Bundle.module.path(forResource: locale, ofType: "lproj"),
           let langBundle = Bundle(path: path) {
            return langBundle.localizedString(forKey: key, value: key, table: "Localizable")
        }
        return Bundle.module.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// 日本語の原文をそのまま鍵にして引く。値の埋め込みもそのまま書ける。英語の文は翻訳表に置く。
    public static func tr(_ text: String.LocalizationValue) -> String {
        String(localized: text, bundle: .module)
    }

    public static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = string(key)
        return String(format: template, locale: Locale.current, arguments: args)
    }

    public static func format(_ key: String, locale: String, _ args: CVarArg...) -> String {
        let template = string(key, locale: locale)
        return String(format: template, locale: Locale(identifier: locale), arguments: args)
    }
}
