import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §8 / §11b / §11c / §11h からの移行。
// 対応表:
//   "AppearanceSettings migrates legacy 120% scale to new 100% baseline and 15pt default" -> appearanceLegacyMigration()
//   "PowerSettings decodes legacy JSON without quitOnSystemSleep, defaulting it on"       -> powerSettingsLegacyQuitOnSystemSleep()
//   "PowerSettings decodes legacy JSON without behaviorLogEnabled, defaulting it on"      -> powerSettingsLegacyBehaviorLogEnabled()
//   "ExperimentalEngineSettings decodes legacy JSON containing the retired autoplay flag" -> experimentalSettingsLegacyAutoplayFlag()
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
}
