import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §4 "Dark Mode CSS & Per-Site Overrides" と §16 "DarkModeActivation Auto" からの移行。
// 対応表:
//   "DarkMode CSS contains invert filter"        -> cssContainsInvertFilter()
//   "DarkMode CSS applies contrast slider"        -> cssAppliesContrastSlider()
//   "DarkMode CSS applies sepia slider"           -> cssAppliesSepiaSlider()
//   "DarkMode CSS applies grayscale slider"       -> cssAppliesGrayscaleSlider()
//   "DarkMode CSS appends custom CSS"             -> cssAppendsCustomCSS()
//   "DarkMode site override disables site"        -> siteOverrideDisablesSite()
//   "DarkMode global stays active for other sites" -> globalStaysActiveForOtherSites()
//   "DarkMode disabled site emits empty CSS"      -> disabledSiteEmitsEmptyCSS()
//   "DarkModeActivation.auto wraps CSS in prefers-color-scheme:dark and migrates legacy JSON" -> autoActivationAndLegacyMigration()
@Suite("DarkMode")
struct DarkModeTests {
    private func makeSettings() -> DarkModeSettings {
        var darkSettings = DarkModeSettings()
        darkSettings.global.isEnabled = true
        darkSettings.global.strategy = .filter
        darkSettings.global.brightness = 110
        darkSettings.global.contrast = 95
        darkSettings.global.sepia = 15
        darkSettings.global.grayscale = 10
        darkSettings.global.customCSS = "a { color: #8ab4f8 !important; }"
        return darkSettings
    }

    @Test("DarkMode CSS contains invert filter")
    func cssContainsInvertFilter() {
        #expect(DarkModeEngine.buildCSS(for: makeSettings().global).contains("invert("))
    }

    @Test("DarkMode CSS applies contrast slider")
    func cssAppliesContrastSlider() {
        #expect(DarkModeEngine.buildCSS(for: makeSettings().global).contains("contrast(0.95)"))
    }

    @Test("DarkMode CSS applies sepia slider")
    func cssAppliesSepiaSlider() {
        #expect(DarkModeEngine.buildCSS(for: makeSettings().global).contains("sepia(0.15)"))
    }

    @Test("DarkMode CSS applies grayscale slider")
    func cssAppliesGrayscaleSlider() {
        #expect(DarkModeEngine.buildCSS(for: makeSettings().global).contains("grayscale(0.10)"))
    }

    @Test("DarkMode CSS appends custom CSS")
    func cssAppendsCustomCSS() {
        #expect(DarkModeEngine.buildCSS(for: makeSettings().global).contains("a { color: #8ab4f8 !important; }"))
    }

    @Test("DarkMode site override disables site")
    func siteOverrideDisablesSite() {
        var darkSettings = makeSettings()
        darkSettings.setEnabled(false, forHost: "dark-native.example")
        #expect(darkSettings.effectiveConfig(forHost: "dark-native.example").isEnabled == false)
        // オン・オフだけの例外なら、色調は全体の変更に追従する。
        darkSettings.global.brightness = 70
        #expect(darkSettings.effectiveConfig(forHost: "dark-native.example").brightness == 70)
        #expect(DarkModeEngine.documentStartScript(settings: darkSettings).contains("dark-native.example"))
        // 全体と同じに戻せば、例外は残らない。
        darkSettings.setEnabled(true, forHost: "dark-native.example")
        #expect(darkSettings.configuredHosts.isEmpty)
    }

    @Test("ページの配色: 専用の色調を持つサイトも、全体のオン・オフに従う")
    func siteThemeFollowsGlobalSwitch() {
        var settings = makeSettings()
        settings.siteOverrides["a.example"] = DarkModeSiteConfig(activation: .light, brightness: 60)
        #expect(settings.effectiveConfig(forHost: "a.example").activation == .light)
        settings.global.isEnabled = false
        #expect(settings.effectiveConfig(forHost: "a.example").isEnabled == false)
        settings.setEnabled(true, forHost: "a.example")
        #expect(settings.effectiveConfig(forHost: "a.example").activation == .light)
        #expect(settings.effectiveConfig(forHost: "b.example").isEnabled == false)
    }

    @Test("ページの配色: 以前の保存データのサイト別オフを引き継ぎ、保存し直しても変わらない")
    func legacySiteSwitchIsMigrated() throws {
        let legacy = #"{"global":{"activation":"On"},"siteOverrides":{"off.example":{"activation":"Off","brightness":80},"on.example":{"activation":"On"}}}"#
        let settings = try JSONDecoder().decode(DarkModeSettings.self, from: Data(legacy.utf8))
        #expect(settings.siteStates == ["off.example": false])
        #expect(settings.effectiveConfig(forHost: "off.example").brightness == 80)
        #expect(try JSONDecoder().decode(DarkModeSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test("DarkMode global stays active for other sites")
    func globalStaysActiveForOtherSites() {
        var darkSettings = makeSettings()
        var override = darkSettings.global
        override.isEnabled = false
        darkSettings.siteOverrides["dark-native.example"] = override
        #expect(darkSettings.effectiveConfig(forHost: "light.example").isEnabled == true)
    }

    @Test("DarkMode disabled site emits empty CSS")
    func disabledSiteEmitsEmptyCSS() {
        var override = makeSettings().global
        override.isEnabled = false
        #expect(DarkModeEngine.buildCSS(for: override).isEmpty)
    }

    @Test("DarkModeActivation.auto wraps CSS in prefers-color-scheme:dark and migrates legacy JSON")
    func autoActivationAndLegacyMigration() {
        let autoCfg = DarkModeSiteConfig(activation: .auto, strategy: .filter)
        let autoCSS = DarkModeEngine.buildCSS(for: autoCfg)
        let hasMediaQuery = autoCSS.contains("@media (prefers-color-scheme: dark)")
        let usesDark = autoCfg.activation.usesDarkColors(systemIsDark: true) == true
        let usesLight = autoCfg.activation.usesDarkColors(systemIsDark: false) == false
            && autoCSS.contains("@media (prefers-color-scheme: light)")

        let legacyJSON = #"{"isEnabled":true,"strategy":"Dynamic","brightness":95,"contrast":105,"sepia":0,"grayscale":0,"customCSS":""}"#
        let migrated = try? JSONDecoder().decode(DarkModeSiteConfig.self, from: Data(legacyJSON.utf8))
        let migratedOK = migrated?.activation == .on && migrated?.brightness == 95

        #expect(hasMediaQuery && usesDark && usesLight && migratedOK)
    }

    @Test("ライト配色は反転せず、明るさの調整が効く")
    func lightColorsDoNotInvert() {
        let css = DarkModeEngine.buildCSS(for: .init(activation: .light, strategy: .filter, brightness: 50, sepia: 20))
        #expect(!css.contains("invert(") && css.contains("brightness(0.43)") && css.contains("sepia(0.20)"))
    }

    @Test("すべての設定を保存して読み戻せる", arguments: DarkModeActivation.allCases)
    func activationSurvivesRoundTrip(activation: DarkModeActivation) throws {
        let data = try JSONEncoder().encode(DarkModeSiteConfig(activation: activation))
        #expect(try JSONDecoder().decode(DarkModeSiteConfig.self, from: data).activation == activation)
        // ライト配色を知らない古い版でも読める値だけを activation に書く。
        let written = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(["Off", "Auto", "On"].contains(try #require(written["activation"] as? String)))
    }

    @Test("クイック切替は全種類を一巡する")
    func quickToggleVisitsEveryMode() {
        var visited: [DarkModeActivation] = [.off]
        for _ in 0..<3 { visited.append(visited.last!.next) }
        #expect(Set(visited) == Set(DarkModeActivation.allCases) && visited.last!.next == .off)
    }

    @Test("スイッチを入れ直すと、保存をまたいでも直前の配色に戻る", arguments: DarkModeActivation.modes)
    func switchRestoresLastMode(mode: DarkModeActivation) throws {
        var config = DarkModeSiteConfig(activation: mode)
        config.isEnabled = false
        #expect(config.activation == .off)
        var restored = try JSONDecoder().decode(DarkModeSiteConfig.self, from: JSONEncoder().encode(config))
        restored.isEnabled = true
        #expect(restored.activation == mode)
    }
}
