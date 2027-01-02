import AppKit
import ArchCore
import SwiftUI

@MainActor
final class ArchAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var onWillTerminate: (() -> Void)?
    var onWillResignActive: (() -> Void)?
    var onDidBecomeActive: (() -> Void)?
    var onWillSleep: (() -> Void)?
    var onSystemDidWake: (() -> Void)?
    var onScreensDidSleep: (() -> Void)?
    var onScreensDidWake: (() -> Void)?
    var onSessionDidResignActive: (() -> Void)?
    var onSessionDidBecomeActive: (() -> Void)?
    var onOpenExternalURLs: (([URL]) -> Void)?

    private var pendingExternalURLs: [URL] = []
    private var lastHandledURLKey: (url: String, at: Date)?

    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var mainWindowObserver: NSObjectProtocol?
    private var settingsWindow: NSWindow?
    private static let settingsAutosaveName = "ArchSettingsWindow"

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let mainWindowObserver {
            NotificationCenter.default.removeObserver(mainWindowObserver)
        }
    }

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

        let wsCenter = NSWorkspace.shared.notificationCenter
        // queue: .main で配送されるため同期実行し、特に willSleepNotification が
        // 非同期 Task の実行前に powerd へスリープ許可を返してしまう取りこぼしを防ぐ (#122)。
        workspaceObservers = [
            wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onWillSleep?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSystemDidWake?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onScreensDidSleep?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onScreensDidWake?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSessionDidResignActive?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSessionDidBecomeActive?() }
            }
        ]

        mainWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let mainWindow = notification.object as? NSWindow else { return }
            Task { @MainActor [weak self] in
                self?.attachSettingsWindowIfVisible(to: mainWindow)
            }
        }
    }

    func showSettingsWindow(store: BrowserStore) {
        let window: NSWindow
        if let existing = settingsWindow {
            window = existing
        } else {
            let hosting = NSHostingController(rootView: SettingsView(store: store))
            // Only constrain minSize from SwiftUI so AppKit allows free resizing to any larger size.
            hosting.sizingOptions = [.minSize]

            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            created.title = L10n.tr("Arch 設定")
            created.isReleasedWhenClosed = false
            created.contentMinSize = NSSize(width: 680, height: 480)
            created.contentViewController = hosting
            created.delegate = self

            if !created.setFrameUsingName(Self.settingsAutosaveName) {
                created.center()
            }
            created.setFrameAutosaveName(Self.settingsAutosaveName)

            settingsWindow = created
            window = created
        }

        if let parent = preferredBrowserWindow(excluding: window) {
            if window.parent !== parent {
                window.parent?.removeChildWindow(window)
                parent.addChildWindow(window, ordered: .above)
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func attachSettingsWindowIfVisible(to mainWindow: NSWindow) {
        guard let window = settingsWindow,
              window.isVisible,
              mainWindow !== window,
              mainWindow.isVisible else { return }
        if window.parent !== mainWindow {
            window.parent?.removeChildWindow(window)
            mainWindow.addChildWindow(window, ordered: .above)
        }
    }

    private func preferredBrowserWindow(excluding excluded: NSWindow) -> NSWindow? {
        if let main = NSApp.mainWindow, main !== excluded, main.isVisible {
            return main
        }
        if let key = NSApp.keyWindow, key !== excluded, key.isVisible {
            return key
        }
        return NSApp.windows.first { $0 !== excluded && $0.isVisible && !$0.isSheet }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === settingsWindow else { return }
        closing.saveFrame(usingName: Self.settingsAutosaveName)
        closing.parent?.removeChildWindow(closing)
    }

    func windowDidResize(_ notification: Notification) {
        guard let resized = notification.object as? NSWindow, resized === settingsWindow else { return }
        resized.saveFrame(usingName: Self.settingsAutosaveName)
    }

    func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? NSWindow, moved === settingsWindow else { return }
        moved.saveFrame(usingName: Self.settingsAutosaveName)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let filtered = urls.filter { url in
            let now = Date()
            if let last = lastHandledURLKey,
               last.url == url.absoluteString,
               now.timeIntervalSince(last.at) < 0.3 {
                return false
            }
            lastHandledURLKey = (url: url.absoluteString, at: now)
            return true
        }
        guard !filtered.isEmpty else { return }
        if let onOpenExternalURLs {
            onOpenExternalURLs(filtered)
        } else {
            pendingExternalURLs.append(contentsOf: filtered)
        }
    }

    func flushPendingExternalURLsIfNeeded() {
        guard let onOpenExternalURLs, !pendingExternalURLs.isEmpty else { return }
        let queued = pendingExternalURLs
        pendingExternalURLs.removeAll()
        onOpenExternalURLs(queued)
    }

    func bringMainBrowserWindowToFront() {
        if let win = NSApp.windows.first(where: {
            !($0 is NSPanel)
                && $0.frameAutosaveName != Self.settingsAutosaveName
                && $0 !== settingsWindow
        }) {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillResignActive(_ notification: Notification) {
        onWillResignActive?()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        onDidBecomeActive?()
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsWindow?.saveFrame(usingName: Self.settingsAutosaveName)
        WebKitSPI.markLaunchStable()
        onWillTerminate?()
    }
}

@main
struct ArchApp: App {
    @NSApplicationDelegateAdaptor(ArchAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var store = BrowserStore()

    private static let mainWindowID = "main-browser-window"

    @MainActor
    private func handleExternalURLs(_ urls: [URL]) {
        let opened = store.openExternalURLs(urls)
        guard !opened.isEmpty else { return }
        if store.openMainWindowCount == 0 {
            openWindow(id: Self.mainWindowID)
            DispatchQueue.main.async {
                appDelegate.bringMainBrowserWindowToFront()
            }
        } else {
            appDelegate.bringMainBrowserWindowToFront()
        }
    }

    init() {
        // Prefer overlay scrollbars inside Arch's own process without altering global macOS settings
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        // Disable macOS WebKit smart dashes/quotes/text replacement before any WKWebView boots
        // so programmatic `document.execCommand("insertText")` (e.g. GitHub's image upload
        // placeholder `<!-- Uploading "image.png"... -->`) is never corrupted into `—>` (#6, #65).
        WebKitSPI.registerDefaultTextSubstitutionPreferences()
    }

    var body: some Scene {
        WindowGroup("Arch", id: Self.mainWindowID) {
            MainWindowView(store: store)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar(removing: .title)
                .windowToolbarFullScreenVisibility(.onHover)
                .onOpenURL { url in
                    handleExternalURLs([url])
                }
                .onAppear {
                    store.delight.connectSystemOutput()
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
                    appDelegate.onSystemDidWake = { [store] in
                        store.handleSystemDidWake()
                    }
                    appDelegate.onScreensDidSleep = { [store] in
                        store.handleScreensDidSleep()
                    }
                    appDelegate.onScreensDidWake = { [store] in
                        store.handleScreensDidWake()
                    }
                    appDelegate.onSessionDidResignActive = { [store] in
                        store.handleSessionDidResignActive()
                    }
                    appDelegate.onSessionDidBecomeActive = { [store] in
                        store.handleSessionDidBecomeActive()
                    }
                    appDelegate.onOpenExternalURLs = { urls in
                        handleExternalURLs(urls)
                    }
                    appDelegate.flushPendingExternalURLsIfNeeded()
                }
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands {
            ArchCommands(store: store) { appDelegate.showSettingsWindow(store: store) }
        }
    }
}
