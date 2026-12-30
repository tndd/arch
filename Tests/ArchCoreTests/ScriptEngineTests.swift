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

    @Test("WebFontEngine sanitizes custom font families, uses system rendering, and removes style on default")
    func webFontScripts() {
        let customWebFont = WebFontEngine.cssSource(for: WebFontConfig(rendering: .system, fontFamily: "Inter\"; body{color:red}"))
        let systemWebFont = WebFontEngine.scriptSource(config: WebFontConfig(rendering: .system, fontFamily: ""))

        // 旧 §8 の移行済み AppearanceSettings の既定値とレガシー値（Regular / Crisp）の移行を確認する
        let legacyJSON = #"{"sidebarFontSize":14.0,"uiScale":1.2,"favoriteColumns":2,"bezelThickness":6.0,"uiFontWeight":"Regular","webFontRendering":"Crisp"}"#
        let migratedAppearance = try? JSONDecoder().decode(AppearanceSettings.self, from: Data(legacyJSON.utf8))

        #expect(!customWebFont.contains("-webkit-font-smoothing")
            && customWebFont.contains("\"Inter bodycolor:red\"")
            && !customWebFont.contains("color:red}")
            && systemWebFont.contains("remove()")
            && migratedAppearance?.uiFontWeight == .medium
            && migratedAppearance?.webFontRendering == .system)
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

    @Test("Injected client scripts minimize background DOM/GPU work on dynamic SPAs")
    func injectedScriptsAvoidNoisyObserversAndIdleGPULayers() {
        let scrollbarJS = OverlayScrollbarEngine.scriptSource(isEnabled: true)
        #expect(!scrollbarJS.contains("will-change: transform, height;"))
        #expect(scrollbarJS.contains("layoutDirty"))
        #expect(scrollbarJS.contains("document.hidden"))
        #expect(scrollbarJS.contains("cachedViewportWidth"))
        #expect(scrollbarJS.contains("removeEventListener('mousemove', onDragMove)"))

        let vaultJS = WebAuthnBridge.clientWorldVaultScriptSource(
            passkeyEnabled: true,
            promptSavePasswords: true,
            channelToken: "testtoken"
        )
        #expect(!vaultJS.contains("attributeFilter: ['type', 'style', 'class'"))
        #expect(vaultJS.contains("nodeMayContainInput"))
        #expect(vaultJS.contains("NON_FORM_LEAF_TAGS"))
        #expect(vaultJS.contains("if (loginDetectTimer !== null) return;"))
        #expect(vaultJS.contains("focusin"))
        #expect(vaultJS.contains("document.hidden"))

        let ytJS = AdBlockEngine.youtubePageUserScriptSource(
            settings: AdBlockSettings(),
            compiled: nil,
            eventChannel: "test-ch"
        )
        #expect(ytJS.contains("safeThenFns"))
        #expect(ytJS.contains("origArrPush.call(this, item)"))

        let faviconJS = PageSupportScripts.faviconExtractorJS
        #expect(faviconJS.contains("isIconLinkNode"))
        #expect(faviconJS.contains("schedulePickIcon"))

        let errorDiagJS = PageSupportScripts.clientErrorObserverJS
        #expect(errorDiagJS.contains("RETRY_DELAYS_MS = [2500, 6000]"))
        #expect(errorDiagJS.contains("SCRIPT_RETRY_DELAYS_MS = [60, 450, 1200]"))
        #expect(errorDiagJS.contains("visibilitychange"))
        #expect(errorDiagJS.contains("attempt="))
    }
}
