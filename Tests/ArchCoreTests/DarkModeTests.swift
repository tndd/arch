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
        var override = darkSettings.global
        override.isEnabled = false
        darkSettings.siteOverrides["dark-native.example"] = override
        #expect(darkSettings.effectiveConfig(forHost: "dark-native.example").isEnabled == false)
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
        let autoCfg = DarkModeSiteConfig(activation: .auto, strategy: .dynamic)
        let autoCSS = DarkModeEngine.buildCSS(for: autoCfg)
        let hasMediaQuery = autoCSS.contains("@media (prefers-color-scheme: dark)")
        let activeDark = autoCfg.isActive(systemIsDark: true) == true
        let inactiveLight = autoCfg.isActive(systemIsDark: false) == false

        let legacyJSON = #"{"isEnabled":true,"strategy":"Dynamic","brightness":95,"contrast":105,"sepia":0,"grayscale":0,"customCSS":""}"#
        let migrated = try? JSONDecoder().decode(DarkModeSiteConfig.self, from: Data(legacyJSON.utf8))
        let migratedOK = migrated?.activation == .on && migrated?.brightness == 95

        #expect(hasMediaQuery && activeDark && inactiveLight && migratedOK)
    }
}
