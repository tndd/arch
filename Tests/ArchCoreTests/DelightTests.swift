import AVFoundation
import Foundation
import Testing
@testable import ArchCore

@Suite("Delight")
@MainActor
struct DelightTests {
    private final class Recorder: DelightOutput {
        var sounds: [DelightSound] = []
        var haptics: [DelightHaptic] = []
        var stops = 0
        func play(_ sound: DelightSound) { sounds.append(sound) }
        func stopSounds() { stops += 1 }
        func tap(_ haptic: DelightHaptic) { haptics.append(haptic) }
    }

    private func makeStore(todayTabs count: Int) -> (BrowserStore, Recorder, [UUID]) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-delight-\(UUID().uuidString)/state.json")
        let store = BrowserStore(stateFileURL: url, enableWebKitCompilation: false)
        let tabs = (0..<count).map { BrowserTab(title: "T\($0)", urlString: "https://example.com/\($0)") }
        store.spaces[store.activeSpaceIndex].tabs = tabs
        store.spaces[store.activeSpaceIndex].activeTabID = nil
        let recorder = Recorder()
        store.delight.output = recorder
        store.delight.roll = { 0.5 }
        for (index, tab) in tabs.enumerated() {
            store.delight.recordRowFrame(CGRect(x: 0, y: index * 34, width: 200, height: 30), for: tab.id)
        }
        return (store, recorder, tabs.map(\.id))
    }

    @Test("続けて閉じると段が上がり、間が空くと最初に戻る")
    func combo() {
        var combo = DelightCombo()
        let start = ContinuousClock.now
        #expect(combo.hit(at: start) == 0)
        #expect(combo.hit(at: start + .seconds(1)) == 1)
        #expect(combo.hit(at: start + .seconds(2)) == 2)
        #expect(combo.hit(at: start + .seconds(10)) == 0)
        for _ in 0..<30 { _ = combo.hit(at: start + .seconds(10)) }
        #expect(combo.hit(at: start + .seconds(10)) == DelightCombo.maxStep)
    }

    @Test("色違いの波紋はおよそ 50 回に 1 回")
    func rarity() {
        let hits = (0..<1000).filter { DelightRarity.draw(Double($0) / 1000) != nil }
        #expect(hits.count == 20)
    }

    @Test("タブを閉じると、その場所に演出が出て音程が上がる")
    func closing() {
        let (store, recorder, ids) = makeStore(todayTabs: 3)
        store.deleteTab(ids[1])
        store.closeOrSleepTab(ids[0])
        #expect(recorder.sounds == [.close(step: 0), .close(step: 1)])
        #expect(recorder.haptics == [.tick, .tick])
        #expect(store.delight.bursts.map(\.rect.minY) == [34, 0])
        #expect(store.activeSpace.tabs.map(\.id) == [ids[2]])
    }

    @Test("まとめて閉じたときの音は 1 回")
    func closingSelection() {
        let (store, recorder, ids) = makeStore(todayTabs: 3)
        store.deleteTabs(ids)
        #expect(recorder.sounds == [.close(step: 0)])
        #expect(store.delight.bursts.count == 3)
    }

    @Test("一括クリアはすぐ終わり、演出は上から順に弾けて低音の触覚で締める")
    func clearing() async throws {
        let (store, recorder, _) = makeStore(todayTabs: 3)
        store.clearTodayTabs()
        #expect(store.activeSpace.todayTabs.isEmpty)
        #expect(recorder.sounds == [.sweep(DelightSweep(count: 3))])
        let starts = store.delight.bursts.map(\.start)
        #expect(starts.count == 3 && starts == starts.sorted() && Set(starts).count == 3)
        for _ in 0..<100 where recorder.haptics.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(recorder.haptics == [.tick, .thud])
    }

    @Test("元に戻すと、途中の演出と音を止める")
    func undo() {
        let (store, recorder, ids) = makeStore(todayTabs: 2)
        let removed = store.removalSnapshot(of: ids)
        store.clearTodayTabs()
        store.restoreRemovedTabs(removed)
        #expect(store.delight.bursts.isEmpty)
        #expect(recorder.stops == 1)
        #expect(store.activeSpace.todayTabs.map(\.id) == ids)
    }

    @Test("オフなら何も出さず、効果音だけも切れる")
    func settings() {
        let (store, recorder, ids) = makeStore(todayTabs: 3)
        store.delight.roll = { 0 }
        store.appearanceSettings.isDelightSoundEnabled = false
        store.deleteTab(ids[0])
        #expect(recorder.sounds.isEmpty && recorder.haptics == [.tick])
        #expect(store.delight.bursts.map(\.rarity) == [.rainbow])
        store.appearanceSettings.delightLevel = .off
        store.deleteTab(ids[1])
        store.clearTodayTabs()
        #expect(recorder.haptics == [.tick] && store.delight.bursts.count == 1)
        #expect(store.delight.clicked() == nil)
    }

    @Test("古い設定や知らない値は既定に戻す")
    func decoding() throws {
        for json in ["{}", #"{"delightLevel":"unknown"}"#] {
            let decoded = try JSONDecoder().decode(AppearanceSettings.self, from: Data(json.utf8))
            #expect(decoded.delightLevel == .full && decoded.isDelightSoundEnabled)
        }
        let custom = AppearanceSettings(delightLevel: .subtle, isDelightSoundEnabled: false)
        let decoded = try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(custom))
        #expect(decoded == custom)
    }

    @Test("効果音は割れず、段ごとに高くなる", arguments: [1, 3, 11, 80])
    func synth(count: Int) throws {
        let pitches = (0...DelightCombo.maxStep).map(DelightSynth.frequency)
        #expect(pitches == pitches.sorted() && Set(pitches).count == pitches.count)
        for sound in [DelightSound.close(step: 9), .sparkle, .sweep(DelightSweep(count: count))] {
            let samples = DelightSynth.samples(for: sound)
            let peak = samples.map(abs).max() ?? 0
            #expect(peak > 0.05 && peak < 1)
            let player = try AVAudioPlayer(data: DelightSynth.wav(samples), fileTypeHint: AVFileType.wav.rawValue)
            #expect(abs(player.duration - Double(samples.count) / DelightSynth.sampleRate) < 0.01)
        }
    }
}
