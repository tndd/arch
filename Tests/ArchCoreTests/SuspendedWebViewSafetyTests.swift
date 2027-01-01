import Foundation
import Testing
@preconcurrency import WebKit
@testable import ArchCore

/// 休眠中の `WKWebView` は、多くの書き込み操作で `NSInternalInconsistencyException` を投げる。
/// MainActor の Task の中でこれが出ると、アプリは落ちないままメインキューが止まる (#199)。
@Suite("休眠タブへの操作")
@MainActor
struct SuspendedWebViewSafetyTests {
    private func withSuspendedTab(
        _ body: (BrowserStore, ManagedWebTab) async throws -> Void
    ) async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-suspended-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(
            stateFileURL: tempDir.appendingPathComponent("state.json"),
            enableWebKitCompilation: false
        )
        let tab = store.openTab(url: URL(string: "https://example.com")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        managed.webView.loadHTMLString("<html><body>休眠</body></html>", baseURL: URL(string: "https://example.com"))
        let deadline = Date().addingTimeInterval(2.5)
        while !finished && Date() < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(await WebKitSPI.suspendPage(managed.webView))
        try await body(store, managed)
    }

    @Test("設定の反映は例外を出さず、復帰後に適用する (#199)")
    func applyingSettingsWaitsForResume() async throws {
        try await withSuspendedTab { store, managed in
            var settings = store.effectiveExperimentalSettings
            let enabled = !managed.webView.isInspectable
            settings.enableWebInspector = enabled

            try WebKitSPI.tryPerformObjC { managed.applyExperimentalSettings(settings) }
            #expect(managed.webView.isInspectable != enabled)

            await WebKitSPI.ensureResumedAsync(managed.webView)
            #expect(managed.webView.isInspectable == enabled)
        }
    }

    @Test("電力状態が切り替わっても、休眠タブから例外が出ない (#199)")
    func powerProfileChangeDoesNotThrow() async throws {
        try await withSuspendedTab { store, _ in
            try WebKitSPI.tryPerformObjC {
                store.applySystemPowerProfile(.init(powerSource: .battery, isLowPowerMode: false))
                store.applySystemPowerProfile(.init(powerSource: .ac, isLowPowerMode: true))
            }
        }
    }
}
