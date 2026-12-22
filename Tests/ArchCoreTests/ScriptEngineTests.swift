import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §9 / §9b / §10 からの移行。
// 対応表:
//   "OverlayScrollbarEngine emits Shadow DOM overlay and cleanup scripts" -> overlayScrollbarScripts()
//   "WebFontEngine emits crisp antialiasing, sanitizes custom font families, and removes style on system default" -> webFontScripts()
//   "PageTranslationEngine detects languages locally and builds DOM patch JS" -> translationDetectionAndPatch()
//   "TranslationSettings enforces per-site Always/Never overrides over default behavior" -> translationSettingsOverrides()
@Suite("ScriptEngines")
struct ScriptEngineTests {
    @Test("OverlayScrollbarEngine emits Shadow DOM overlay and cleanup scripts")
    func overlayScrollbarScripts() {
        let enabledSB = OverlayScrollbarEngine.scriptSource(isEnabled: true)
        let disabledSB = OverlayScrollbarEngine.scriptSource(isEnabled: false)
        #expect(enabledSB.contains("attachShadow")
            && enabledSB.contains("scrollbar-width: none")
            && enabledSB.contains(".track.visible .thumb")
            && disabledSB.contains("remove()"))
    }

    @Test("WebFontEngine emits crisp antialiasing, sanitizes custom font families, and removes style on system default")
    func webFontScripts() {
        let crispWebFont = WebFontEngine.scriptSource(config: WebFontConfig(rendering: .crisp, fontFamily: ""))
        let customWebFont = WebFontEngine.cssSource(for: WebFontConfig(rendering: .crisp, fontFamily: "Inter\"; body{color:red}"))
        let systemWebFont = WebFontEngine.scriptSource(config: WebFontConfig(rendering: .system, fontFamily: ""))

        // 旧 §8 の移行済み AppearanceSettings の既定値も併せて確認する（旧 ArchCheck の §9b と同じ複合条件）
        let legacyJSON = #"{"sidebarFontSize":14.0,"uiScale":1.2,"favoriteColumns":2,"bezelThickness":6.0}"#
        let migratedAppearance = try? JSONDecoder().decode(AppearanceSettings.self, from: Data(legacyJSON.utf8))

        #expect(crispWebFont.contains("-webkit-font-smoothing: antialiased")
            && customWebFont.contains("\"Inter bodycolor:red\"")
            && !customWebFont.contains("color:red}")
            && systemWebFont.contains("remove()")
            && migratedAppearance?.uiFontWeight == .regular
            && migratedAppearance?.webFontRendering == .crisp)
    }

    @Test("PageTranslationEngine detects languages locally and builds DOM patch JS")
    func translationDetectionAndPatch() {
        let enDetected = PageTranslationEngine.detectLanguageCode(from: [
            ExtractedTextSegment(id: "0", text: "Welcome to the Swift programming language documentation for macOS.")
        ])
        let jaDetected = PageTranslationEngine.detectLanguageCode(from: [
            ExtractedTextSegment(id: "0", text: "これはmacOS向けのネイティブブラウザアプリケーションです。")
        ])
        let patchJS = PageTranslationEngine.applyTranslationsJS([(id: "0", translated: "こんにちは")])
        #expect(enDetected == "en" && jaDetected == "ja" && patchJS.contains("こんにちは"))
    }

    @Test("TranslationSettings enforces per-site Always/Never overrides over default behavior")
    func translationSettingsOverrides() {
        var trSettings = TranslationSettings(targetLanguage: "ja", behavior: .prompt)
        trSettings.setRule(.alwaysTranslate, forHost: "news.ycombinator.com")
        trSettings.setRule(.neverTranslate, forHost: "github.com")
        #expect(trSettings.effectiveBehavior(forHost: "news.ycombinator.com") == .autoTranslate
            && trSettings.effectiveBehavior(forHost: "github.com") == .off
            && trSettings.effectiveBehavior(forHost: "example.com") == .prompt)
    }
}
