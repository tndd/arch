import AppKit
import ArchCore
import SwiftUI

@MainActor
final class ArchAppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?
    var onWillResignActive: (() -> Void)?
    var onDidBecomeActive: (() -> Void)?
    var onWillSleep: (() -> Void)?

    private var willSleepObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure SwiftPM-launched executable behaves like a foreground macOS GUI app
        NSApp.setActivationPolicy(.regular)
        if let bundled = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: bundled) {
            NSApp.applicationIconImage = icon
        } else {
            // Fallback when launched directly via `swift run` outside .app bundle
            let localIcon = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/AppIcon.png")
            if let icon = NSImage(contentsOf: localIcon) {
                NSApp.applicationIconImage = icon
            }
        }
        NSApp.activate(ignoringOtherApps: true)

        willSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onWillSleep?()
            }
        }
    }

    func applicationWillResignActive(_ notification: Notification) {
        onWillResignActive?()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        onDidBecomeActive?()
    }

    func applicationWillTerminate(_ notification: Notification) {
        WebKitSPI.markLaunchStable()
        onWillTerminate?()
    }
}

@main
struct ArchApp: App {
    @NSApplicationDelegateAdaptor(ArchAppDelegate.self) private var appDelegate
    @State private var store = BrowserStore()

    init() {
        // Prefer overlay scrollbars inside Arch's own process without altering global macOS settings
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
    }

    var body: some Scene {
        WindowGroup("Arch") {
            MainWindowView(store: store)
                .onAppear {
                    appDelegate.onWillTerminate = { [store] in
                        store.logAppTerminating()
                        store.saveImmediately()
                    }
                    appDelegate.onWillResignActive = { [store] in
                        store.handleAppWillResignActive()
                    }
                    appDelegate.onDidBecomeActive = { [store] in
                        store.handleAppDidBecomeActive()
                    }
                    appDelegate.onWillSleep = { [store] in
                        store.handleSystemWillSleep()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") {
                    store.presentCommandBar(mode: .newTab)
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Focus URL Bar") {
                    store.presentCommandBar(mode: .editCurrentURL)
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Pin / Unpin Tab") {
                    store.togglePinActiveTab()
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("New Folder…") {
                    store.presentNewFolderSheet(parentFolderID: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Divider()

                Button("Close / Sleep Tab") {
                    store.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("Copy Current URL") {
                    store.copyCurrentURL()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Open Current Page in Safari") {
                    store.openCurrentInSafari()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(after: .textEditing) {
                Divider()

                Button("ページ内を検索…") {
                    store.presentFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("次を検索") {
                    store.findNextInPage()
                }
                .keyboardShortcut("g", modifiers: .command)

                Button("前を検索") {
                    store.findPreviousInPage()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            }

            CommandMenu("Navigate") {
                Button("Back") {
                    store.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("Forward") {
                    store.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("Reload Page") {
                    store.reloadOrStop()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Zoom In") {
                    store.zoomInActiveTab()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Zoom In (=)") {
                    store.zoomInActiveTab()
                }
                .keyboardShortcut("=", modifiers: .command)

                Button("Zoom Out") {
                    store.zoomOutActiveTab()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size") {
                    store.resetZoomActiveTab()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("Previous Tab") {
                    store.selectRelativeTab(offset: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])

                Button("Next Tab") {
                    store.selectRelativeTab(offset: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])

                Button("Previous Space") {
                    store.selectRelativeSpace(offset: -1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Button("Next Space") {
                    store.selectRelativeSpace(offset: 1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Divider()

                Button("Toggle Sidebar") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.toggleSidebar()
                    }
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Library: History") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer(section: .history)
                    }
                }
                .keyboardShortcut("y", modifiers: .command)

                Button("Library: Spaces") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer(section: .spaces)
                    }
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Toggle Forced Dark Mode") {
                    store.toggleDarkModeQuick()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("Toggle Ad Blocker on Current Site") {
                    store.toggleAdBlockForCurrentSite()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("Translate Page (On-Device)") {
                    store.toggleOrTranslateActiveTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }

            CommandMenu("Spaces") {
                Button("New Space…") {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("Clear Today Tabs") {
                    store.clearTodayTabs()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button("Switch to Tab \(index)") {
                        store.selectTabAtIndex(index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                }

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button("Switch to Space \(index)") {
                        store.selectSpaceAtIndex(index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .control)
                }
            }
        }

        Settings {
            SettingsView(store: store)
        }
        .windowResizability(.contentMinSize)
    }
}
