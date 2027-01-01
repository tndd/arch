import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §8 / §11b / §11c / §11h からの移行。
// 対応表:
//   "AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default" -> appearanceLegacyMigration()
//   "PowerSettings decodes legacy JSON without quitOnSystemSleep, defaulting it on"       -> powerSettingsLegacyQuitOnSystemSleep()
//   （現在は既定オフ。旧キーの true も引き継がない）
//   "PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on"      -> powerSettingsLegacyBehaviorLogEnabled()
//   "ExperimentalEngineSettings decodes legacy JSON containing the retired autoplay flag" -> experimentalSettingsLegacyAutoplayFlag()
// Issue #38 で追加:
//   "ExperimentalEngineSettings decodes partial JSON with most keys missing"               -> experimentalSettingsMissingKeys()
//   "Settings structs decode an empty JSON object to their defaults"                      -> settingsDecodeEmptyObjectToDefaults()
//   "Settings structs keep provided values when sibling keys are missing"                 -> settingsKeepProvidedValues()
@Suite("SettingsDecoding")
struct SettingsDecodingTests {
    @Test("AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default")
    func appearanceLegacyMigration() {
        let legacyJSON = #"{"sidebarFontSize":14.0,"uiScale":1.2,"favoriteColumns":2,"bezelThickness":6.0}"#
        let migratedAppearance = try? JSONDecoder().decode(AppearanceSettings.self, from: Data(legacyJSON.utf8))
        #expect(migratedAppearance?.uiScale == 1.0 && migratedAppearance?.sidebarFontSize == 15.0)
    }

    @Test("Space decodes and clamps per-Space sidebar blur preferences with legacy defaults")
    func spaceSidebarBlurDecoding() throws {
        let id = UUID().uuidString
        let legacyJSON = #"{"id":"\#(id)","name":"Work"}"#
        let legacySpace = try JSONDecoder().decode(Space.self, from: Data(legacyJSON.utf8))
        #expect(legacySpace.isSidebarBlurEnabled == true)
        #expect(legacySpace.sidebarBlurMaterial == .hudWindow)
        #expect(legacySpace.sidebarThemeOpacity == 0.60)

        let customJSON = #"{"id":"\#(id)","name":"Work","isSidebarBlurEnabled":false,"sidebarBlurMaterial":"menu","sidebarThemeOpacity":1.5}"#
        let decoded = try JSONDecoder().decode(Space.self, from: Data(customJSON.utf8))
        #expect(decoded.isSidebarBlurEnabled == false)
        #expect(decoded.sidebarBlurMaterial == .menu)
        #expect(decoded.sidebarThemeOpacity == 1.0)

        let negativeJSON = #"{"id":"\#(id)","name":"Work","sidebarThemeOpacity":-0.25}"#
        let clampedLow = try JSONDecoder().decode(Space.self, from: Data(negativeJSON.utf8))
        #expect(clampedLow.sidebarThemeOpacity == 0.0)
    }

    @Test("PowerSettings ignores the legacy quitOnSystemSleep key, defaulting it off")
    func powerSettingsLegacyQuitOnSystemSleep() {
        let legacy = #"{"autoSleepIdleTabs":false,"idleSleepMinutes":15,"pauseMediaInBackgroundTabs":true,"sleepHiddenSpacesOnSwitch":true,"quitOnSystemSleep":true}"#
        guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else {
            Issue.record("Failed to decode legacy PowerSettings JSON")
            return
        }
        #expect(decoded.quitOnSystemSleep == false
            && decoded.autoSleepIdleTabs == false
            && decoded.idleSleepMinutes == 15
            && decoded.pauseMediaInBackgroundTabs == true
            && decoded.sleepHiddenSpacesOnSwitch == true)
    }

    @Test("PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on")
    func powerSettingsLegacyBehaviorLogEnabled() {
        let legacy = #"{"autoSleepIdleTabs":true,"idleSleepMinutes":20,"pauseMediaInBackgroundTabs":false,"sleepHiddenSpacesOnSwitch":false,"quitOnSystemSleepOptIn":true}"#
        guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else {
            Issue.record("Failed to decode legacy PowerSettings JSON")
            return
        }
        #expect(decoded.behaviorLogEnabled == true
            && decoded.quitOnSystemSleep == true
            && decoded.adaptiveBatteryPowerSaving == true)
    }

    // ExperimentalEngineSettings backward compatibility: state.json written while
    // enableInvisibleAutoplayBlock existed must still decode after its removal
    @Test("ExperimentalEngineSettings decodes legacy JSON containing the retired autoplay flag")
    func experimentalSettingsLegacyAutoplayFlag() {
        let legacy = #"{"masterSPIEnabled":true,"enableEscalatingTimerThrottling":true,"inactiveSchedulingPolicy":0,"enableNearSuspendedAssertions":true,"enableLowPowerWebGL":true,"enableInvisibleAutoplayBlock":true,"disableAggressiveTileRetention":true,"enableBackgroundAnimationFreeze":true,"enableDeepPageSuspend":false,"prefer60FPS":true,"showResourceUsageOverlay":false,"showCompositingBorders":false}"#
        guard let decoded = try? JSONDecoder().decode(ExperimentalEngineSettings.self, from: Data(legacy.utf8)) else {
            Issue.record("Failed to decode legacy ExperimentalEngineSettings JSON")
            return
        }
        #expect(decoded.masterSPIEnabled == true
            && decoded.inactiveSchedulingPolicy == .suspend
            && decoded.enableDeepPageSuspend == false)
    }

    // The other direction of the Issue #38 failure: a decoder must also tolerate
    // keys that are *absent* (a build that dropped a field writes JSON without it).
    // The old synthesized decoder threw on the first missing key and the whole
    // state was lost; the fallback decoder must default each missing field.
    @Test("ExperimentalEngineSettings decodes partial JSON with most keys missing")
    func experimentalSettingsMissingKeys() {
        let partial = #"{"masterSPIEnabled":false,"enableDeepPageSuspend":true}"#
        guard let decoded = try? JSONDecoder().decode(ExperimentalEngineSettings.self, from: Data(partial.utf8)) else {
            Issue.record("Failed to decode partial ExperimentalEngineSettings JSON")
            return
        }
        #expect(decoded.masterSPIEnabled == false
            && decoded.enableDeepPageSuspend == true
            && decoded.inactiveSchedulingPolicy == .throttle
            && decoded.enableBackgroundAnimationFreeze == false
            && decoded.disableAggressiveTileRetention == false
            && decoded.enableNearSuspendedAssertions == false
            && decoded.prefer60FPS == true
            && decoded.showCompositingBorders == false)
    }

    @Test("Settings structs decode an empty JSON object to their defaults")
    func settingsDecodeEmptyObjectToDefaults() {
        let empty = Data("{}".utf8)
        #expect((try? JSONDecoder().decode(AdBlockSettings.self, from: empty)) == AdBlockSettings())
        #expect((try? JSONDecoder().decode(DarkModeSettings.self, from: empty)) == DarkModeSettings())
        #expect((try? JSONDecoder().decode(TranslationSettings.self, from: empty)) == TranslationSettings())
        #expect((try? JSONDecoder().decode(ExperimentalEngineSettings.self, from: empty)) == ExperimentalEngineSettings())
        #expect((try? JSONDecoder().decode(BitwardenSettings.self, from: empty)) == BitwardenSettings())
    }

    @Test("Settings structs keep provided values when sibling keys are missing")
    func settingsKeepProvidedValues() {
        let adBlock = try? JSONDecoder().decode(AdBlockSettings.self, from: Data(#"{"isEnabled":false,"blockAds":false}"#.utf8))
        #expect(adBlock?.isEnabled == false && adBlock?.blockAds == false && adBlock?.blockTrackers == true)
        let bitwarden = try? JSONDecoder().decode(BitwardenSettings.self, from: Data(#"{"isEnabled":false,"cliPath":"/opt/bw"}"#.utf8))
        #expect(bitwarden?.isEnabled == false
            && bitwarden?.cliPath == "/opt/bw"
            && bitwarden?.serverURL == "https://vault.bitwarden.com")
        let translation = try? JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"targetLanguage":"en"}"#.utf8))
        #expect(translation?.targetLanguage == "en" && translation?.behavior == .iconOnly)

        // Legacy state with `.prompt` before migration automatically migrates to `.iconOnly` (#87),
        // while an explicit post-migration `.prompt` choice is preserved.
        let legacyPrompt = try? JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"behavior":"Ask"}"#.utf8))
        #expect(legacyPrompt?.behavior == .iconOnly)
        let explicitPrompt = try? JSONDecoder().decode(TranslationSettings.self, from: Data(#"{"behavior":"Ask","didMigratePromptDefault":true}"#.utf8))
        #expect(explicitPrompt?.behavior == .prompt)
        let darkMode = try? JSONDecoder().decode(DarkModeSettings.self, from: Data(#"{"siteOverrides":{}}"#.utf8))
        #expect(darkMode?.global.activation == .off && darkMode?.siteOverrides.isEmpty == true)
    }

    @Test("SettingsCategory order matches app-specific -> URL SiteControl order -> Experimental last")
    func settingsCategoryOrderAndJapaneseTitles() {
        #expect(SettingsCategory.allCases == [
            .appearance,
            .translation,
            .power,
            .passwords,
            .adBlock,
            .darkMode,
            .experimental
        ])
        #expect(SettingsCategory.allCases.last == .experimental)
        let grouped = SettingsCategoryGroup.allCases.flatMap { SettingsCategory.categories(in: $0) }
        #expect(grouped == SettingsCategory.allCases)
        #expect(SettingsCategory.allCases.allSatisfy { !$0.title.isEmpty && !$0.subtitle.isEmpty })
    }

    @Test("ExperimentalEngineSettings defaults enableWebInspector to false and decodes legacy JSON safely")
    func webInspectorDefaultsAndBackwardCompatibility() {
        let defaults = ExperimentalEngineSettings()
        #expect(defaults.enableWebInspector == false)

        let legacy = #"{"masterSPIEnabled":true}"#
        let decoded = try? JSONDecoder().decode(ExperimentalEngineSettings.self, from: Data(legacy.utf8))
        #expect(decoded?.enableWebInspector == false)

        let enabledJSON = #"{"enableWebInspector":true}"#
        let enabled = try? JSONDecoder().decode(ExperimentalEngineSettings.self, from: Data(enabledJSON.utf8))
        #expect(enabled?.enableWebInspector == true)
    }
}
