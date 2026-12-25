import AppKit
import SwiftUI
import Testing
@testable import ArchCore

@Suite("SidebarInteraction", .serialized)
struct SidebarInteractionTests {
    @MainActor
    private func makeTestStore() -> (BrowserStore, URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-sidebar-test-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("state.json")
        let store = BrowserStore(stateFileURL: tempURL, enableWebKitCompilation: false)
        return (store, tempDir)
    }

    @MainActor
    private func findViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let matched = root as? T {
            result.append(matched)
        }
        for sub in root.subviews {
            result.append(contentsOf: findViews(of: type, in: sub))
        }
        return result
    }

    @MainActor
    @Test("CommandBar open at minimum window width never blocks first click on sidebar tab (including row edges)")
    func commandBarDoesNotBlockSidebarTabClickEvenAtNarrowWidth() async throws {
        let (store, tempDir) = makeTestStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tab1 = store.openTab(url: URL(string: "https://example.com")!, activate: false, isPinned: true)
        let tab2 = store.openTab(url: URL(string: "https://swift.org")!, activate: false, isPinned: false)
        store.presentCommandBar(mode: .newTab)

        // Minimum window width (860pt) — previously CommandBar (700pt centered) overlapped sidebar!
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: MainWindowView(store: store))
        hostingView.frame = NSRect(x: 0, y: 0, width: 860, height: 640)
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        hostingView.layoutSubtreeIfNeeded()

        let interactionViews = findViews(of: SidebarItemInteractionNSView.self, in: hostingView)
        #expect(!interactionViews.isEmpty)

        // Every tab row interaction view should now cover the full padded row height (>= 28pt)
        let tabRowViews = interactionViews.filter { $0.convert($0.bounds, to: nil).width > 150 }
        #expect(!tabRowViews.isEmpty)
        for rowView in tabRowViews {
            let rect = rowView.convert(rowView.bounds, to: nil)
            #expect(rect.height >= 28.0)
            // Verify center, left edge, right edge, top edge, and bottom edge all hit the row directly
            let samplePoints = [
                NSPoint(x: rect.midX, y: rect.midY),
                NSPoint(x: rect.minX + 3, y: rect.midY),
                NSPoint(x: rect.maxX - 3, y: rect.midY),
                NSPoint(x: rect.midX, y: rect.minY + 3),
                NSPoint(x: rect.midX, y: rect.maxY - 3)
            ]
            for pt in samplePoints {
                let hit = hostingView.hitTest(pt)
                #expect(hit === rowView)
            }
        }

        // Click the first tab row's right-side area (which previously overlapped CommandBar at width=860)
        let target = try #require(tabRowViews.last)
        let rect = target.convert(target.bounds, to: nil)
        let clickPoint = NSPoint(x: rect.maxX - 10, y: rect.minY + 4)

        let downEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 10,
            clickCount: 1,
            pressure: 1.0
        ))
        let upEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.04,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 11,
            clickCount: 1,
            pressure: 0.0
        ))

        NSApp.sendEvent(downEvent)
        try? await Task.sleep(for: .milliseconds(30))
        NSApp.sendEvent(upEvent)
        try? await Task.sleep(for: .milliseconds(80))

        #expect(store.isCommandBarPresented == false)
        #expect(store.activeTab != nil)
        _ = (tab1, tab2)
    }
}
