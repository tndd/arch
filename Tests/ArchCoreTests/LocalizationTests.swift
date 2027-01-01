import ArchCore
import Foundation
import Testing

@Suite("Localization")
struct LocalizationTests {
    @Test("Localizable.xcstrings stays valid and in sync with ja.lproj and en.lproj without legacy terminology (#85, #71)")
    func catalogIntegrityAndTerminologyConsistency() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let xcstringsURL = root.appendingPathComponent("Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: xcstringsURL)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        #expect(strings.count >= 60)

        let forbiddenLegacyJapaneseTerms = ["お気に入り", "ピン留め"]

        for (key, entry) in strings {
            let locs = try #require(entry["localizations"] as? [String: [String: Any]])
            let jaExpected = ((locs["ja"]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? ""
            let enExpected = ((locs["en"]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? ""
            #expect(!jaExpected.isEmpty, "Missing ja translation for \(key)")
            #expect(!enExpected.isEmpty, "Missing en translation for \(key)")

            // Verify runtime Bundle.module lookup matches catalog for both ja and en
            let jaActual = L10n.string(key, locale: "ja")
            let enActual = L10n.string(key, locale: "en")
            #expect(jaActual == jaExpected, "ja.lproj drift for key \(key)")
            #expect(enActual == enExpected, "en.lproj drift for key \(key)")

            // Enforce #71 terminology guideline (グリッド / タイル / ストック / フロー)
            for forbidden in forbiddenLegacyJapaneseTerms {
                #expect(!jaActual.contains(forbidden), "Legacy term '\(forbidden)' found in ja translation for \(key)")
            }
        }
    }

    @Test("L10n formats parameterized strings cleanly in both Japanese and English (#85)")
    func parameterizedFormatting() {
        #expect(L10n.format("toast.zoom", locale: "ja", 125) == "ズーム 125%")
        #expect(L10n.format("toast.zoom", locale: "en", 125) == "Zoom 125%")
        #expect(L10n.format("menu.switchToTab", locale: "ja", 3) == "タブ 3 へ切替")
        #expect(L10n.format("menu.switchToTab", locale: "en", 3) == "Switch to Tab 3")
    }

    @Test("値を埋め込んだ文は、翻訳側の順序で値が入る")
    func interpolatedMessages() {
        let name = "a%@b"
        #expect(L10n.tr("「\(name)」を削除しました", locale: "ja") == "「a%@b」を削除しました")
        #expect(L10n.tr("「\(name)」を削除しました", locale: "en") == "Deleted “a%@b”")
        #expect(L10n.tr("翻訳中… (\(3)/\(10))", locale: "en") == "Translating… (3/10)")
        #expect(L10n.tr("翻訳表にない文 \(1)", locale: "en") == "翻訳表にない文 1")
    }

    @Test("ソース中の L10n.tr の文は、すべて翻訳表にある")
    func everySourceMessageIsTranslated() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let known = try #require(catalog["strings"] as? [String: Any])
        let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = Array(try String(contentsOf: file, encoding: .utf8))
            let marker = Array("L10n.tr(\"")
            var index = 0
            while index + marker.count < source.count {
                guard source[index] == "L", Array(source[index..<(index + marker.count)]) == marker else { index += 1; continue }
                index += marker.count
                let key = Self.messageKey(in: source, from: &index)
                #expect(known[key] != nil, "\(file.lastPathComponent): 「\(key)」が翻訳表にない")
                checked += 1
            }
        }
        #expect(checked > 600)
    }

    /// 文字列リテラルの中身を読み、埋め込みを `%@` に置き換えて返す。
    private static func messageKey(in source: [Character], from index: inout Int) -> String {
        var key = ""
        while index < source.count, source[index] != "\"" {
            guard source[index] == "\\" else { key.append(source[index]); index += 1; continue }
            index += 1
            guard source[index] == "(" else { key.append(source[index] == "n" ? "\n" : source[index]); index += 1; continue }
            key += "%@"
            index += 1
            var depth = 1
            while depth > 0 {
                switch source[index] {
                case "(": depth += 1
                case ")": depth -= 1
                case "\"":
                    index += 1
                    _ = messageKey(in: source, from: &index)
                default: break
                }
                index += 1
            }
        }
        return key
    }
}
