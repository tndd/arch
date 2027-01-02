import Foundation

/// 画面文言は ArchCore/Resources/{ja,en}.lproj/Localizable.strings を直接編集する。
/// 固定キーは両言語に登録し、tr の日本語原文には英訳だけを追加する。
public enum L10n {
    /// 画面の文言と同じ言語。日付の曜日などを文言に合わせるために使う。
    public static let locale = Locale(identifier: Bundle.module.preferredLocalizations.first ?? "ja")

    /// キーが登録されていなければ、そのまま返す。
    public static func string(_ key: String, locale: String? = nil) -> String {
        if let locale,
           let path = Bundle.module.path(forResource: locale, ofType: "lproj"),
           let langBundle = Bundle(path: path) {
            return langBundle.localizedString(forKey: key, value: key, table: "Localizable")
        }
        return Bundle.module.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// 日本語の原文をそのまま鍵にして引く。値の埋め込みもそのまま書ける。
    /// 英訳では値の位置を `%@`（順序を変えるときは `%2$@`）で表す。
    /// 翻訳がない文は原文のまま表示する。
    public static func tr(_ message: Message, locale: String? = nil) -> String {
        let template = string(message.key, locale: locale)
        let values = message.values
        guard !values.isEmpty else { return template }

        var next = 0
        return template.replacing(/%(?:([0-9]+)\$)?@/) { match in
            let index = match.1.flatMap { Int($0) }.map { $0 - 1 } ?? next
            if match.1 == nil { next += 1 }
            return values.indices.contains(index) ? values[index] : String(match.0)
        }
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

    public static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = string(key)
        return String(format: template, locale: Locale.current, arguments: args)
    }

    public static func format(_ key: String, locale: String, _ args: CVarArg...) -> String {
        let template = string(key, locale: locale)
        return String(format: template, locale: Locale(identifier: locale), arguments: args)
    }
}
