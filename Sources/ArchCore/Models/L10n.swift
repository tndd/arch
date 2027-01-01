import Foundation

/// Centralized localization lookup backed by `Resources/Localizable.xcstrings` and
/// SwiftPM-bundled `ja.lproj` / `en.lproj` `Localizable.strings` tables (#85).
public enum L10n {
    /// 画面の文言と同じ言語。日付の曜日などを文言に合わせるために使う。
    public static let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "ja")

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

    /// 日本語の原文をそのまま鍵にして引く。値の埋め込みもそのまま書ける。
    /// 翻訳は `Resources/Localizable.xcstrings` に置き、値の位置は `%@`（順序を変えるときは `%2$@`）で表す。
    /// 翻訳がない文は原文のまま表示する。
    public static func tr(_ message: Message, locale: String? = nil) -> String {
        fill(string(message.key, locale: locale), with: message.values)
    }

    /// 埋め込みを含む文。値を鍵から外し、`"残り \(n) 件"` を `"残り %@ 件"` と値の組にする。
    public struct Message: ExpressibleByStringInterpolation, Sendable {
        let key: String
        let values: [String]

        public init(stringLiteral value: String) {
            key = value
            values = []
        }

        public init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            values = stringInterpolation.values
        }

        public struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var values: [String] = []

            public init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity + interpolationCount * 2)
            }

            public mutating func appendLiteral(_ literal: String) { key += literal }

            public mutating func appendInterpolation(_ value: some Any) {
                key += "%@"
                values.append(String(describing: value))
            }
        }
    }

    private static func fill(_ template: String, with values: [String]) -> String {
        guard !values.isEmpty else { return template }
        var result = "", next = 0
        var rest = template[...]
        while let mark = rest.range(of: #"%(\d+\$)?@"#, options: .regularExpression) {
            result += rest[..<mark.lowerBound]
            let position = Int(rest[mark].filter(\.isNumber))
            let index = position.map { $0 - 1 } ?? next
            if position == nil { next += 1 }
            if values.indices.contains(index) { result += values[index] }
            rest = rest[mark.upperBound...]
        }
        return result + rest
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
