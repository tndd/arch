import AppKit
import Foundation
import Testing
@testable import ArchCore

/// メインキューが止まると `Task @MainActor` も `DispatchQueue.main.async` も実行されない (#199)。
/// `await` を挟まない MainActor のテストは同じ状態になるので、その間に監視が再開できることを確かめる。
@MainActor
@Suite("停止監視の再開")
struct HangWatchdogRearmTests {
    private final class FakeBrowserWindow: NSWindow {
        var occluded = false
        var key = false
        override var isVisible: Bool { true }
        override var isMiniaturized: Bool { false }
        override var isKeyWindow: Bool { key }
        override var isMainWindow: Bool { false }
        override var occlusionState: NSWindow.OcclusionState { occluded ? [] : .visible }
    }

    private final class Fixture {
        let directory: URL
        let logger: BehaviorLogger
        let watchdog: MainThreadHangWatchdog
        let store: BrowserStore
        let window: FakeBrowserWindow

        @MainActor
        init() {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("arch-rearm-\(UUID().uuidString)", isDirectory: true)
            let logger = BehaviorLogger(directory: directory.appendingPathComponent("stall"))
            self.logger = logger
            watchdog = MainThreadHangWatchdog(checkInterval: 0.03, stallThreshold: 0.05, hangThreshold: 0.08) {
                _, _, isOngoing in
                logger.log(kind: isOngoing ? "mainThreadHang" : "mainThreadStall")
            }
            store = BrowserStore(
                stateFileURL: directory.appendingPathComponent("state.json"),
                enableWebKitCompilation: false
            )
            let window = FakeBrowserWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled], backing: .buffered, defer: true
            )
            window.isReleasedWhenClosed = false
            self.window = window
            store.hangWatchdog = watchdog
            store.browserWindowsProvider = { [window] }
            // 窓が裏に回って監視が止まった後の状態。
            store.isAppActive = true
            store.hasVisibleMainWindow = false
        }

        deinit {
            watchdog.stop()
            logger.close()
            try? FileManager.default.removeItem(at: directory)
        }

        var stallEvents: [BehaviorLogEvent] {
            let stallDirectory = directory.appendingPathComponent("stall")
            return BehaviorLogReader.availableDayStamps(in: stallDirectory)
                .flatMap { BehaviorLogReader.events(in: stallDirectory, dayStamp: $0) }
        }
    }

    @Test("遮蔽の通知だけで監視が再開し、その後の停止が記録に残る")
    func occlusionNotificationRearmsWithoutTheMainQueue() {
        let fixture = Fixture()
        let store = fixture.store
        let coordinator = WindowChromeConfigurator(
            onWindowVisibilityEvent: { store.syncHangWatchdogState() }
        ).makeCoordinator()
        coordinator.installWindowVisibilityObservers(for: fixture.window)
        #expect(!fixture.watchdog.isMonitoring)

        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: fixture.window
        )
        #expect(fixture.watchdog.isMonitoring)

        // メインスレッドは応答しないまま。監視側の遅れを見込んで余裕をもって待つ。
        for _ in 0..<50 where fixture.stallEvents.isEmpty {
            Thread.sleep(forTimeInterval: 0.1)
        }
        #expect(fixture.stallEvents.contains { $0.kind == "mainThreadHang" })
    }

    @Test("アクティブ化直後に遮蔽状態が古いままでも、キーウィンドウがあれば監視する")
    func staleOcclusionWithKeyWindowStillArms() {
        let fixture = Fixture()
        fixture.window.occluded = true
        fixture.window.key = true
        fixture.store.syncHangWatchdogState()
        #expect(fixture.watchdog.isMonitoring)
    }

    @Test("非アクティブ・画面消灯・窓が隠れている間は監視しない (App Nap を妨げない #97)")
    func staysIdleInBackground() {
        let fixture = Fixture()
        fixture.store.isAppActive = false
        fixture.store.syncHangWatchdogState()
        #expect(!fixture.watchdog.isMonitoring)

        fixture.store.isAppActive = true
        fixture.store.isScreenAwake = false
        fixture.store.syncHangWatchdogState()
        #expect(!fixture.watchdog.isMonitoring)

        fixture.store.isScreenAwake = true
        fixture.window.occluded = true
        fixture.store.syncHangWatchdogState()
        #expect(!fixture.watchdog.isMonitoring)
    }
}
