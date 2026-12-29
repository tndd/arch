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
            created.title = "Arch 設定"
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
            CommandGroup(after: .appInfo) {
                Button(L10n.string("menu.checkUpdates")) {
                    store.checkForUpdates(userInitiated: true)
                }
                .disabled(store.isCheckingForUpdates)
            }

            CommandGroup(replacing: .appSettings) {
                Button(L10n.string("menu.settings")) {
                    appDelegate.showSettingsWindow(store: store)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button(L10n.string("menu.newTab")) {
                    store.presentCommandBar(mode: .newTab)
                }
                .keyboardShortcut("t", modifiers: .command)

                Button(L10n.string("menu.reopenClosedTab")) {
                    _ = store.reopenLastClosedTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!store.canReopenClosedTab)

                Button(L10n.string("menu.focusURLBar")) {
                    store.presentCommandBar(mode: .editCurrentURL)
                }
                .keyboardShortcut("l", modifiers: .command)

                Button(L10n.string("menu.toggleStockTab")) {
                    store.togglePinActiveTab()
                }
                .keyboardShortcut("d", modifiers: .command)

                Button(L10n.string("menu.newFolder")) {
                    store.beginNewFolderInline(parentFolderID: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Divider()

                Button(L10n.string("menu.closeOrSleepTab")) {
                    store.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: .command)

                Button(L10n.string("menu.copyCurrentURL")) {
                    store.copyCurrentURL()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button(L10n.string("menu.openInSafari")) {
                    store.openCurrentInSafari()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .printItem) {
                Button(L10n.string("menu.print")) {
                    store.printActiveTab()
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(store.activeTab == nil)
            }

            CommandGroup(after: .textEditing) {
                Divider()

                Button(L10n.string("menu.findInPage")) {
                    store.presentFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(L10n.string("menu.findNext")) {
                    store.findNextInPage()
                }
                .keyboardShortcut("g", modifiers: .command)

                Button(L10n.string("menu.findPrevious")) {
                    store.findPreviousInPage()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            }

            CommandMenu(L10n.string("menu.navigate")) {
                Button(L10n.string("menu.back")) {
                    store.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)

                Button(L10n.string("menu.forward")) {
                    store.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)

                Button(L10n.string("menu.reload")) {
                    store.reloadActiveTab()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button(L10n.string("menu.hardReload")) {
                    store.reloadActiveTab(ignoringCache: true)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button(L10n.string("menu.toggleMute")) {
                    store.toggleMuteActiveTab()
                }
                .keyboardShortcut("m", modifiers: [.command, .option])

                Divider()

                Button(L10n.string("menu.zoomIn")) {
                    store.zoomInActiveTab()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button(L10n.string("menu.zoomInAlt")) {
                    store.zoomInActiveTab()
                }
                .keyboardShortcut("=", modifiers: .command)

                Button(L10n.string("menu.zoomOut")) {
                    store.zoomOutActiveTab()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button(L10n.string("menu.actualSize")) {
                    store.resetZoomActiveTab()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button(L10n.string("menu.previousTab")) {
                    store.selectRelativeTab(offset: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])

                Button(L10n.string("menu.nextTab")) {
                    store.selectRelativeTab(offset: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])

                Button(L10n.string("menu.previousSpace")) {
                    store.selectRelativeSpace(offset: -1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Button(L10n.string("menu.nextSpace")) {
                    store.selectRelativeSpace(offset: 1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Divider()

                Button(L10n.string("menu.toggleSidebar")) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.toggleSidebar()
                    }
                }
                .keyboardShortcut("s", modifiers: .command)

                Button(L10n.string("menu.libraryHistory")) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer(section: .history)
                    }
                }
                .keyboardShortcut("y", modifiers: .command)

                Button(L10n.string("menu.librarySpaces")) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer(section: .spaces)
                    }
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button(L10n.string("menu.libraryDownloads")) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.toggleLibraryDrawer(section: .downloads)
                    }
                }
                .keyboardShortcut("l", modifiers: [.command, .option])

                Button(L10n.string("menu.toggleDarkMode")) {
                    store.toggleDarkModeQuick()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button(L10n.string("menu.toggleAdBlock")) {
                    store.toggleAdBlockForCurrentSite()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button(L10n.string("menu.translatePage")) {
                    store.toggleOrTranslateActiveTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
            }

            CommandMenu(L10n.string("menu.spaces")) {
                Button(L10n.string("menu.newSpace")) {
                    store.editingSpaceID = nil
                    store.isSpaceEditorPresented = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button(L10n.string("menu.clearFlowTabs")) {
                    store.clearTodayTabs()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button(L10n.format("menu.switchToTab", index)) {
                        store.selectTabAtIndex(index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                }

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button(L10n.format("menu.switchToSpace", index)) {
                        store.selectSpaceAtIndex(index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .control)
                }
            }
        }
    }
}
