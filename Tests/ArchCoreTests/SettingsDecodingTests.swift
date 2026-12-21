import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §8 / §11b / §11c からの移行。
// 対応表:
//   "AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default" -> appearanceLegacyMigration()
//   "PowerSettings decodes legacy JSON without quitOnSystemSleep, defaulting it on"       -> powerSettingsLegacyQuitOnSystemSleep()
//   "PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on"      -> powerSettingsLegacyBehaviorLogEnabled()
@Suite("SettingsDecoding")
struct SettingsDecodingTests {
    @Test("AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default")
    func appearanceLegacyMigration() {
        let legacyJSON = #"{"sidebarFontSize":14.0,"uiScale":1.2,"favoriteColumns":2,"bezelThickness":6.0}"#
        let migratedAppearance = try? JSONDecoder().decode(AppearanceSettings.self, from: Data(legacyJSON.utf8))
        #expect(migratedAppearance?.uiScale == 1.0 && migratedAppearance?.sidebarFontSize == 15.0)
    }

    @Test("PowerSettings decodes legacy JSON without quitOnSystemSleep, defaulting it on")
    func powerSettingsLegacyQuitOnSystemSleep() {
        let legacy = #"{"autoSleepIdleTabs":false,"idleSleepMinutes":15,"pauseMediaInBackgroundTabs":true,"sleepHiddenSpacesOnSwitch":true}"#
        guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else {
            Issue.record("Failed to decode legacy PowerSettings JSON")
            return
        }
        #expect(decoded.quitOnSystemSleep == true
            && decoded.autoSleepIdleTabs == false
            && decoded.idleSleepMinutes == 15
            && decoded.pauseMediaInBackgroundTabs == true
            && decoded.sleepHiddenSpacesOnSwitch == true)
    }

    @Test("PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on")
    func powerSettingsLegacyBehaviorLogEnabled() {
        let legacy = #"{"autoSleepIdleTabs":true,"idleSleepMinutes":20,"pauseMediaInBackgroundTabs":false,"sleepHiddenSpacesOnSwitch":false,"quitOnSystemSleep":false}"#
        guard let decoded = try? JSONDecoder().decode(PowerSettings.self, from: Data(legacy.utf8)) else {
            Issue.record("Failed to decode legacy PowerSettings JSON")
            return
        }
        #expect(decoded.behaviorLogEnabled == true && decoded.quitOnSystemSleep == false)
    }
}
