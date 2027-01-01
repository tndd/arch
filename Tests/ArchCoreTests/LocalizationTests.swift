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
}
