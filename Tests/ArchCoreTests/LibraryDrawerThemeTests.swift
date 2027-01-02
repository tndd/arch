import AppKit
import SwiftUI
import Testing
@testable import ArchCore

@Suite("LibraryDrawerTheme", .serialized)
@MainActor
struct LibraryDrawerThemeTests {
    @Test("ライブラリのパネルはスペースの明暗に合わせる（#211）",
          arguments: [LibrarySection.history, .spaces, .downloads, .activity], [false, true])
    func followsAppearance(section: LibrarySection, isDark: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(stateFileURL: directory.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.isSystemDarkMode = isDark
        store.activeLibrarySection = section
        store.isHistoryDrawerPresented = true
        for (title, url) in [("記事 1", "http://127.0.0.1/a"), ("記事 2", "http://127.0.0.1/b"), ("別のサイト", "http://localhost/c")] {
            store.history.record(title: title, urlString: url, spaceID: store.activeSpaceID)
        }
        let view = LibraryDrawerView(store: store)
        let width = LibraryDrawerAnimation.width(of: section)
        let host = NSHostingView(rootView: view.frame(width: width, height: 600))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        // パネルの外の外観と逆でも、スペースの明暗どおりに描く。
        host.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["ARCH_SNAPSHOT_DIR"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("drawer-\(section)-\(isDark ? "dark" : "light").png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        var light = 0, dark = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                if luminance > 0.6 { light += 1 }
                if luminance < 0.4 { dark += 1 }
            }
        }
        // 地の色が面積の大半を占める。
        if isDark { #expect(dark > light * 4) } else { #expect(light > dark * 4) }
    }
}

@Suite("SiteControlPageColors", .serialized)
@MainActor
struct SiteControlPageColorsTests {
    @Test("サイトの一覧の配色スイッチは、全サイト共通の設定を変える（#212）")
    func overviewSwitchIsGlobal() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(stateFileURL: directory.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.openTab(url: URL(string: "http://127.0.0.1/")!)
        #expect(store.activeHost == "127.0.0.1")
        let view = SiteControlPopoverView(store: store)

        view.pageColorSwitch.wrappedValue = true
        view.pageColorMode.wrappedValue = .light

        #expect(store.darkModeSettings.global.activation == .light)
        #expect(store.darkModeSettings.siteStates.isEmpty)
        #expect(store.darkModeSettings.siteOverrides.isEmpty)
    }
}
