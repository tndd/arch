import ArchCore
import Foundation
import Testing

@Suite("Localization")
struct LocalizationTests {
    @Test("日英の固定キー、書式、実際の表示と用語を照合する (#85, #71)")
    func localizationTables() throws {
        func table(_ language: String) throws -> [String: String] {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/ArchCore/Resources/\(language).lproj/Localizable.strings")
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            return try #require(plist as? [String: String])
        }

        func arguments(_ text: String) -> [String] {
            var next = 1
            return text.matches(of: /%(?:([0-9]+)\$)?(@|lld|%)/).map { match in
                if match.2 == "%" { return "%%" }
                if let position = match.1 { return "\(position):\(match.2)" }
                defer { next += 1 }
                return "\(next):\(match.2)"
            }.sorted()
        }

        let ja = try table("ja")
        let en = try table("en")
        #expect(ja.count >= 60)
        #expect(Set(ja.keys) == Set(en.keys.filter { $0.wholeMatch(of: /[A-Za-z]+\.[A-Za-z0-9.]+/) != nil }))

        for (key, translation) in en {
            let original = ja[key] ?? key
            #expect(!original.isEmpty && !translation.isEmpty, "\(key)")
            #expect(arguments(original) == arguments(translation), "\(key)")
            #expect(L10n.string(key, locale: "ja") == original)
            #expect(L10n.string(key, locale: "en") == translation)
            #expect(!original.contains("お気に入り") && !original.contains("ピン留め"), "\(key)")
        }
    }


    @Test("L10n formats parameterized strings cleanly in both Japanese and English (#85)")
    func parameterizedFormatting() {
        #expect(L10n.format("toast.zoom", locale: "ja", 125) == "ズーム 125%")
        #expect(L10n.format("toast.zoom", locale: "en", 125) == "Zoom 125%")
        #expect(L10n.format("menu.switchToTab", locale: "ja", 3) == "タブ 3 へ切替")
        #expect(L10n.format("menu.switchToTab", locale: "en", 3) == "Switch to Tab 3")
    }

    @Test("埋め込み値は再解釈せず、未翻訳の文は原文で表示する")
    func interpolatedMessages() {
        #expect(L10n.tr("完了率 \(100)%", locale: "en") == "完了率 100%")
        let name = "a%@b"
        #expect(L10n.tr("「\(name)」を削除しました", locale: "ja") == "「a%@b」を削除しました")
        #expect(L10n.tr("「\(name)」を削除しました", locale: "en") == "Deleted “a%@b”")
        #expect(L10n.tr("翻訳中… (\(3)/\(10))", locale: "en") == "Translating… (3/10)")
        #expect(L10n.tr("翻訳表にない文 \(1)", locale: "en") == "翻訳表にない文 1")
    }
}
