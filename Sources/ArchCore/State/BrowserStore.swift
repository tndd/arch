import AppKit
import Foundation
import Observation
import SwiftUI
@preconcurrency import Translation
@preconcurrency import WebKit

public enum CommandBarMode: Equatable, Sendable {
    case newTab
    case editCurrentURL
    case newTabInFolder(UUID)
}

public enum LibrarySection: String, CaseIterable, Identifiable, Sendable {
    case spaces = "スペース"
    case history = "履歴"
    case activity = "アクティビティ"
    public var id: String { rawValue }
}

public enum SiteControlTab: String, CaseIterable, Identifiable, Sendable {
    case overview = "Site"
    case passwords = "Passwords"
    case adBlock = "AdBlock"
    case darkMode = "Dark"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .overview: return "globe"
        case .passwords: return "key.fill"
        case .adBlock: return "shield.lefthalf.filled"
        case .darkMode: return "moon.fill"
        }
    }
}

public enum PendingWebAuthnPrompt: Identifiable, Sendable {
    case get(WebAuthnGetRequest)
    case create(WebAuthnCreateRequest)

    public var id: String {
        switch self {
        case .get(let req): return req.id
        case .create(let req): return req.id
        }
    }

    public var tabID: UUID {
        switch self {
        case .get(let req): return req.tabID
        case .create(let req): return req.tabID
        }
    }

    public var rpId: String {
        switch self {
        case .get(let req): return req.rpId
        case .create(let req): return req.rpId
        }
    }
}

public struct PendingSavePasswordPrompt: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let urlString: String
    public let host: String
    public let title: String
    public let username: String
    public let password: String
}

internal struct PendingTranslationJob {
    let tabID: UUID
    let segments: [ExtractedTextSegment]
    let sourceCode: String
    let targetCode: String
}

@MainActor
@Observable
public final class BrowserStore {
    public var spaces: [Space]
    public var activeSpaceID: UUID
    /// Favorite grid tabs shared across all Spaces (Arc-style persistent Favorites).
    public var sharedFavorites: [BrowserTab]
    /// Persistent WKWebsiteDataStore identifier shared by all tabs in `sharedFavorites`
    /// so logins remain consistent regardless of which Space is currently active.
    public var favoritesProfileID: UUID
    public var isSidebarVisible: Bool = true
    public var sidebarWidth: CGFloat = 224

    public var isCommandBarPresented: Bool = false
    public var commandBarMode: CommandBarMode = .newTab
    public var isFindBarPresented: Bool = false
    public var findBarQuery: String = ""
    public var findBarFocusRequestID: Int = 0
    public var findMatchIndex: Int = 0
    public var findTotalMatches: Int = 0
    public var findHasExecuted: Bool = false
    @ObservationIgnored
    internal var findSearchTask: Task<Void, Never>?
    public var isSpaceEditorPresented: Bool = false
    public var editingSpaceID: UUID?

    /// When set, the corresponding folder row renders an inline auto-focused text field (Arc-style).
    public var inlineRenamingFolderID: UUID?

    public var isHistoryDrawerPresented: Bool = false
    public var activeLibrarySection: LibrarySection = .spaces
    public var isSiteControlPresented: Bool = false
    public var siteControlActiveTab: SiteControlTab = .overview
    public var history: [HistoryEntry] = []

    public var adBlockSettings: AdBlockSettings
    public var darkModeSettings: DarkModeSettings
    public var appearanceSettings: AppearanceSettings
    public var translationSettings: TranslationSettings
    public var powerSettings: PowerSettings
    public var experimentalSettings: ExperimentalEngineSettings
    public var bitwardenSettings: BitwardenSettings
    public var spiSafeModeRevision: Int = 0
    public var siteZoomLevels: [String: Double]
    public var compiledRuleCount: Int = 0
    public var isSystemDarkMode: Bool = BrowserStore.detectSystemDarkMode()

    // Bitwarden Vault runtime state (never persisted in state.json)
    public var bitwardenStatus: BitwardenCLIStatus?
    public var bitwardenItems: [BitwardenVaultItem] = []
    public var isBitwardenUnlocked: Bool = false
    public var isBitwardenBusy: Bool = false
    public var bitwardenErrorMessage: String?
    public var hasStoredBitwardenKeychainSession: Bool = BitwardenKeychain.hasSavedUnlockCredentials
    public var pendingWebAuthnPrompt: PendingWebAuthnPrompt?
    public var pendingSavePasswordPrompt: PendingSavePasswordPrompt?

    @ObservationIgnored
    internal var bitwardenSessionToken: String?
    public var toastMessage: String?
    public var dismissedDRMDomains: Set<String> = []

    /// Tracks which tab IDs currently have live WKWebViews in memory (for Arc-style pinned tab sleep indicator).
    public var loadedTabIDs: Set<UUID> = []

    /// Tabs whose WebView has settled content to show (its first load finished or failed,
    /// so the unpainted pre-load background is gone). Runtime only, never persisted.
    public var contentReadyTabIDs: Set<UUID> = []
    /// Favorite tabs currently being prewarmed in-window behind the visible canvas.
    /// Runtime only, never persisted.
    public var prewarmingFavoriteTabIDs: Set<UUID> = []
    /// The most recent active tab known to have content to show. `displayedManagedTab`
    /// keeps it on screen while a newly selected tab's WebView is still loading its first
    /// page. Runtime only, never persisted.
    @ObservationIgnored
    internal var heldDisplayTabID: UUID?
    /// Per-tab scheduled Display Hold release tasks (brief post-commit paint grace +
    /// bounded fallback timeout so a slow SPA or cancelled navigation can never hold forever).
    @ObservationIgnored
    internal var displayHoldReleaseTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored
    internal var favoritePrewarmTask: Task<Void, Never>?
    @ObservationIgnored
    internal let allowsAutomaticFavoritePrewarm: Bool
    /// Brief paint grace after `didCommit` before revealing a newly loaded tab.
    internal var displayHoldCommitGrace: Duration = .milliseconds(120)
    /// Upper bound for Display Hold on a cold tab before revealing the live WebView anyway.
    internal var displayHoldFallbackTimeout: Duration = .milliseconds(1500)

    /// On-device Apple Translation framework state
    public var translationConfiguration: TranslationSession.Configuration?
    public var tabTranslationStates: [UUID: PageTranslationStatus] = [:]
    public var tabDetectedLanguages: [UUID: String] = [:]
    public var isTranslationPopoverPresented: Bool = false
    public var dismissedPromptDomains: Set<String> = []

    @ObservationIgnored
    internal var pendingTranslationJob: PendingTranslationJob?
    @ObservationIgnored
    internal var managedTabs: [UUID: ManagedWebTab] = [:]
    /// Last time each tab was observed playing audio. Feeds the grace period in the unified
    /// audible-tab check (`isAudibleTab`), so a momentary silence (buffering, ad break, track
    /// change) does not drop a playing tab's exemption. Runtime only, never persisted.
    @ObservationIgnored
    internal var lastAudibleAtByTabID: [UUID: Date] = [:]
    /// Tabs that have already received the full silent-backgrounding writes. The idle monitor's
    /// re-backgrounding uses this to write only on the audible→silent transition, never as a
    /// per-minute steady-state cost. Runtime only, never persisted.
    @ObservationIgnored
    internal var silentBackgroundedTabIDs: Set<UUID> = []
    /// Mirrors NSApplication activation state, maintained by `handleAppWillResignActive` /
    /// `handleAppDidBecomeActive`, so the idle monitor can re-background the visible tab
    /// while the app is inactive.
    @ObservationIgnored
    internal var isAppActive = true
    /// Append-only behavior log ("strong history") writer. The log files live next to
    /// state.json in a `BehaviorLog/` folder. Runtime wiring only; events are recorded
    /// through `logBehavior`, which honors `powerSettings.behaviorLogEnabled`.
    @ObservationIgnored
    internal let behaviorLogger: BehaviorLogger
    /// Tabs playing audio at the last sample, so the log records audio start/stop
    /// transitions only, never a per-minute steady state. Runtime only.
    @ObservationIgnored
    internal var audibleSnapshotTabIDs: Set<UUID> = []
    /// Tabs holding a WebKit sleep disabler at the last sample, for acquire/release
    /// transition events in the behavior log. Runtime only.
    @ObservationIgnored
    internal var sleepDisablerSnapshotTabIDs: Set<UUID> = []
    /// Tabs already logged as kept awake by an idle-sleep decision, so the per-minute
    /// idle monitor logs that decision once per tab instead of every tick. Runtime only.
    @ObservationIgnored
    internal var powerKeptLoggedTabIDs: Set<UUID> = []
    /// Store-initiated navigation kind ("back" / "forward" / "reload" / "typed") waiting
    /// to label the next URL change of that tab in the behavior log. Runtime only.
    @ObservationIgnored
    internal var pendingNavigationKindByTabID: [UUID: (kind: String, at: Date)] = [:]
    /// Why the app is terminating: "normal", or "sleepQuit" when `handleSystemWillSleep`
    /// initiated the quit. Read by `logAppTerminating`. Runtime only.
    @ObservationIgnored
    internal var terminationDetail = "normal"
    /// Number of main windows currently on screen, maintained by
    /// `handleMainWindowAppeared` / `handleMainWindowDisappeared` (wired to
    /// `MainWindowView`'s appear/disappear). Runtime only.
    @ObservationIgnored
    public private(set) var openMainWindowCount = 0
    /// True after the last window closed and every loaded tab was stopped
    /// (`stopAllTabsForWindowClose`); the next window appearance resumes the visible
    /// tab. Runtime only.
    @ObservationIgnored
    public private(set) var stoppedTabsForWindowClose = false
    @ObservationIgnored
    internal var compiledContentRuleLists: [WKContentRuleList] = []
    @ObservationIgnored
    internal var compiledAdBlockRules: CompiledAdBlockRules
    @ObservationIgnored
    internal let stateFileURL: URL
    @ObservationIgnored
    internal let historyFileURL: URL
    @ObservationIgnored
    internal var saveWorkItem: DispatchWorkItem?
    @ObservationIgnored
    internal var historySaveWorkItem: DispatchWorkItem?
    @ObservationIgnored
    internal var toastTask: Task<Void, Never>?
    @ObservationIgnored
    internal var tabsAwaitingFaviconAfterHostChange: Set<UUID> = []
    @ObservationIgnored
    private var appearanceObserver: NSObjectProtocol?

    public init(stateFileURL: URL? = nil, enableWebKitCompilation: Bool = true) {
        let resolvedURL = stateFileURL ?? Self.defaultStateFileURL()
        self.stateFileURL = resolvedURL
        self.historyFileURL = resolvedURL.deletingLastPathComponent().appendingPathComponent("history.json")
        self.history = Self.loadHistory(from: self.historyFileURL)

        if enableWebKitCompilation {
            // Engage crash-loop safe-mode check before any WKWebView or Private SPI runs
            WebKitSPI.beginLaunchGuard(nearStateFile: resolvedURL)
        }

        let initialAdBlock: AdBlockSettings
        let stateLoad = Self.loadStateFile(from: resolvedURL)
        var unusableStateBackup: URL? = nil
        if case .unusable = stateLoad {
            // The state file exists but could not be used (decode failure or no
            // spaces). Preserve it before the seeded defaults are saved over it,
            // so a format mismatch between builds can never silently wipe the
            // user's spaces and tabs again (Issue #38).
            unusableStateBackup = Self.backupUnusableStateFile(at: resolvedURL)
        }
        if case .loaded(let loaded) = stateLoad {
            var migratedSpaces = loaded.spaces
            var collectedFavorites: [BrowserTab] = loaded.sharedFavorites ?? []
            var seenFavoriteIDs = Set(collectedFavorites.map(\.id))
            var legacyFavoriteProfileID: UUID?

            // Migrate any per-Space favorite tabs from legacy state.json into `sharedFavorites`,
            // preserving the profileID of the first Space that owned favorites so existing
            // logins (Gmail, Gemini, Muse, YouTube, etc.) stay signed in seamlessly.
            for sIdx in migratedSpaces.indices {
                let spaceFavs = migratedSpaces[sIdx].tabs.filter { $0.isFavorite }
                if !spaceFavs.isEmpty {
                    if legacyFavoriteProfileID == nil {
                        legacyFavoriteProfileID = migratedSpaces[sIdx].profileID
                    }
                    for var fav in spaceFavs {
                        fav.isFavorite = true
                        fav.isPinned = false
                        fav.folderID = nil
                        if seenFavoriteIDs.insert(fav.id).inserted {
                            collectedFavorites.append(fav)
                        }
                    }
                    migratedSpaces[sIdx].tabs.removeAll { $0.isFavorite }
                }
            }

            self.spaces = migratedSpaces
            self.activeSpaceID = loaded.activeSpaceID ?? migratedSpaces[0].id
            self.sharedFavorites = collectedFavorites
            self.favoritesProfileID = loaded.favoritesProfileID ?? legacyFavoriteProfileID ?? migratedSpaces[0].profileID
            self.isSidebarVisible = loaded.isSidebarVisible
            self.sidebarWidth = CGFloat(min(380, max(180, loaded.sidebarWidth)))
            initialAdBlock = loaded.adBlockSettings
            self.adBlockSettings = initialAdBlock
            self.darkModeSettings = loaded.darkModeSettings
            self.appearanceSettings = loaded.appearanceSettings
            self.translationSettings = loaded.translationSettings
            self.powerSettings = loaded.powerSettings
            self.experimentalSettings = loaded.experimentalSettings
            self.bitwardenSettings = loaded.bitwardenSettings
            self.siteZoomLevels = loaded.siteZoomLevels
        } else {
            let defaults = Self.makeDefaultSpaces()
            self.spaces = defaults
            self.activeSpaceID = defaults[0].id
            self.sharedFavorites = Self.makeDefaultSharedFavorites()
            self.favoritesProfileID = defaults[0].profileID
            self.isSidebarVisible = true
            self.sidebarWidth = 224
            initialAdBlock = AdBlockSettings()
            self.adBlockSettings = initialAdBlock
            self.darkModeSettings = DarkModeSettings()
            self.appearanceSettings = AppearanceSettings()
            self.translationSettings = TranslationSettings()
            self.powerSettings = PowerSettings()
            self.experimentalSettings = ExperimentalEngineSettings()
            self.bitwardenSettings = BitwardenSettings()
            self.siteZoomLevels = [:]
        }

        self.behaviorLogger = BehaviorLogger(
            directory: resolvedURL.deletingLastPathComponent()
                .appendingPathComponent("BehaviorLog", isDirectory: true)
        )
        self.allowsAutomaticFavoritePrewarm = enableWebKitCompilation

        // The bundled rule build (~150k rules) takes seconds, so it must
        // not run synchronously here: the launch task below builds and
        // compiles the rules in the background via `recompileAdBlocker`
        // and applies the result to every managed tab when it lands.
        // Until then the store carries the empty placeholder.
        self.compiledAdBlockRules = .empty
        self.compiledRuleCount = 0

        if let backup = unusableStateBackup {
            logBehavior(
                "stateLoadFailed",
                detail: "state.json was unusable; original preserved as \(backup.lastPathComponent)"
            )
        }

        // On every app launch, reset all Pinned and Favorite tabs back to their fixed home URL
        // and start on an empty canvas with the Cmd+T Command Bar ready.
        for fIdx in self.sharedFavorites.indices {
            self.sharedFavorites[fIdx].resetToPinnedHome()
        }
        for sIdx in self.spaces.indices {
            for tIdx in self.spaces[sIdx].tabs.indices {
                if self.spaces[sIdx].tabs[tIdx].isPinned || self.spaces[sIdx].tabs[tIdx].isFavorite {
                    self.spaces[sIdx].tabs[tIdx].resetToPinnedHome()
                }
            }
            self.spaces[sIdx].activeTabID = nil
        }
        self.commandBarMode = .newTab
        self.isCommandBarPresented = true

        if enableWebKitCompilation {
            Task { @MainActor [weak self] in
                await self?.recompileAdBlocker(reloadActive: false)
                self?.scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(350))
                await self?.refreshBitwardenStatus()
            }
            startIdleSleepMonitor()
            startSystemAppearanceObserver()
            let restoredTabCount = sharedFavorites.count + spaces.reduce(0) { $0 + $1.tabs.count }
            logBehavior("appLaunched", detail: "spaces=\(spaces.count) tabs=\(restoredTabCount)")
        }
    }

    private static func detectSystemDarkMode() -> Bool {
        if let app = NSApp {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    private func startSystemAppearanceObserver() {
        refreshSystemDarkMode()
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                self?.refreshSystemDarkMode()
            }
        }
    }

    public func refreshSystemDarkMode() {
        let nowDark = Self.detectSystemDarkMode()
        if isSystemDarkMode != nowDark {
            isSystemDarkMode = nowDark
        }
    }

    /// Cleanly dismisses transient URL-bar popovers before tab/space switches, URL navigation,
    /// overlay presentations, or app deactivation so macOS never leaves an orphaned NSPopover window.
    public func dismissTransientPopovers() {
        if isSiteControlPresented {
            isSiteControlPresented = false
        }
        if isTranslationPopoverPresented {
            isTranslationPopoverPresented = false
        }
    }

    public func handleAppWillResignActive() {
        dismissTransientPopovers()
        isAppActive = false
        logBehavior("appWillResignActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        // The visible tab used to stay fully foreground whenever Arch lost focus (other app,
        // minimised, idle) because backgrounding only ever ran on tab switches. Apply the same
        // background power state to it here; `handleAppDidBecomeActive` resumes it on return.
        // An audible tab (playing now, or within the grace period) keeps its media and stays
        // out of `silentBackgroundedTabIDs`, so the idle monitor re-backgrounds it once its
        // playback has ended and the grace has expired.
        guard let id = activeTab?.id, let managed = managedTabs[id] else { return }
        let audible = isAudibleTab(id)
        if audible {
            silentBackgroundedTabIDs.remove(id)
        } else {
            if powerSettings.pauseMediaInBackgroundTabs {
                managed.setMediaPlaybackSuspended(true)
            }
            silentBackgroundedTabIDs.insert(id)
        }
        // Same grace-aware handoff as tab switching: Deep Page Suspend must not re-decide
        // audibility on an instant snapshot after the store already granted the exemption.
        managed.setBackgroundPowerState(true, settings: experimentalSettings, isAudible: audible)
    }

    /// Called when macOS is about to sleep. With `quitOnSystemSleep` on, Arch terminates through
    /// the normal path (applicationWillTerminate → saveImmediately), so nothing stays resident
    /// across sleep / DarkWake cycles and tabs restore on next launch.
    public func handleSystemWillSleep() {
        logBehavior("systemWillSleep", detail: powerSettings.quitOnSystemSleep ? "willQuit" : "settingOff")
        guard powerSettings.quitOnSystemSleep else { return }
        terminationDetail = "sleepQuit"
        NSApp.terminate(nil)
    }

    public func handleAppDidBecomeActive() {
        isAppActive = true
        logBehavior("appDidBecomeActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        refreshSystemDarkMode()
        // While the last-window-close stop is in effect there is no window to show
        // the visible tab in, so activation alone must not resume it: switching back
        // to Arch with Cmd+Tab opens no window, yet would otherwise lift the media
        // suspension and background state applied by `stopAllTabsForWindowClose`.
        // The only resume trigger in that state is a window appearing
        // (`handleMainWindowAppeared`). The tab also stays in
        // `silentBackgroundedTabIDs`, matching its still-stopped state.
        if !stoppedTabsForWindowClose {
            resumeActiveTabIfNeeded()
        }
        for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
            if window.ignoresMouseEvents {
                window.ignoresMouseEvents = false
            }
        }
    }

    /// A main window appeared. When the previous window state was "last window closed,
    /// all tabs stopped", the visible tab resumes through the same path as app
    /// activation. App activation alone cannot cover this: closing every window
    /// leaves Arch the active app, so reopening a window fires no become-active.
    public func handleMainWindowAppeared() {
        openMainWindowCount += 1
        if stoppedTabsForWindowClose {
            stoppedTabsForWindowClose = false
            resumeActiveTabIfNeeded()
        }
        if openMainWindowCount == 1 {
            scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(500))
        }
    }

    /// A main window disappeared. Only the last one matters: the app itself stays
    /// resident (the normal macOS arrangement), but no page work may continue with
    /// no window to show it in, so every loaded tab is stopped.
    public func handleMainWindowDisappeared() {
        openMainWindowCount = max(0, openMainWindowCount - 1)
        guard openMainWindowCount == 0, !stoppedTabsForWindowClose else { return }
        stopAllTabsForWindowClose()
    }

    /// Stops every loaded tab because the last window closed. Unlike the
    /// backgrounding paths there is no audible exemption: closing the window is the
    /// user's explicit instruction, so even a playing tab (e.g. a favorite YouTube
    /// tile left visible — favorites have no close of their own and the visible tab
    /// is exempt from every other power path) is silenced. Tabs stay loaded and are
    /// not reset, so a reopened window returns through `resumeActiveTabIfNeeded`
    /// without a reload.
    internal func stopAllTabsForWindowClose() {
        cancelFavoritePrewarm()
        stoppedTabsForWindowClose = true
        for (tabID, managed) in managedTabs {
            managed.setMediaPlaybackSuspended(true)
            managed.setBackgroundPowerState(true, settings: experimentalSettings, isAudible: false)
            silentBackgroundedTabIDs.insert(tabID)
        }
        logBehavior("windowClosed", detail: "stopped \(managedTabs.count) tab\(managedTabs.count == 1 ? "" : "s")")
    }

    // MARK: - Computed Properties

    public var activeSpaces: [Space] {
        spaces.filter { !$0.isArchived }
    }

    public var archivedSpaces: [Space] {
        spaces.filter { $0.isArchived }
    }

    public var activeSpaceIndex: Int {
        if let idx = spaces.firstIndex(where: { $0.id == activeSpaceID && !$0.isArchived }) {
            return idx
        }
        return spaces.firstIndex(where: { !$0.isArchived }) ?? 0
    }

    public var activeSpace: Space {
        get { spaces[activeSpaceIndex] }
        set { spaces[activeSpaceIndex] = newValue }
    }

    public var activeTab: BrowserTab? {
        guard let activeTabID = activeSpace.activeTabID else {
            return nil
        }
        if let favorite = sharedFavorites.first(where: { $0.id == activeTabID }) {
            return favorite
        }
        return activeSpace.tabs.first(where: { $0.id == activeTabID })
    }

    /// Looks up a tab across the shared Favorites grid and all Spaces.
    public func tab(withID tabID: UUID) -> BrowserTab? {
        if let favorite = sharedFavorites.first(where: { $0.id == tabID }) {
            return favorite
        }
        for space in spaces {
            if let tab = space.tabs.first(where: { $0.id == tabID }) {
                return tab
            }
        }
        return nil
    }

    /// Flattened visual order for the given Space (shared Favorites grid first, followed by
    /// the Space's pinned tabs/folders and Today tabs) for Cmd+1…9 and Cmd+Opt+Up/Down.
    public func orderedVisibleTabs(in space: Space) -> [BrowserTab] {
        var result: [BrowserTab] = []
        result.append(contentsOf: sharedFavorites)
        let spaceTabs = space.orderedVisibleTabs
        if result.isEmpty {
            return spaceTabs
        }
        let favIDs = Set(result.map(\.id))
        result.append(contentsOf: spaceTabs.filter { !favIDs.contains($0.id) })
        return result
    }

    /// Pure side-effect-free lookup for SwiftUI `View.body` rendering (never mutates `@Observable` state
    /// or creates a `WKWebView` while `SwiftUI.Update` holds its graph lock).
    public var loadedActiveManagedTab: ManagedWebTab? {
        guard let tab = activeTab else { return nil }
        guard loadedTabIDs.contains(tab.id) else { return nil }
        return managedTabs[tab.id]
    }

    /// The tab whose WebView should actually be on screen. When the active tab's WebView
    /// has not settled its first load yet (e.g. a favorite tile being opened, which creates
    /// a fresh WKWebView), the previously displayed tab stays on screen instead of exposing
    /// the unpainted WebView's blank chrome-colored background — the same "hold the previous
    /// frame until the new page paints" behavior as Arc and Zen. Pure side-effect-free
    /// lookup, safe for `View.body` rendering like `loadedActiveManagedTab`; a stale
    /// `heldDisplayTabID` is harmless because the held tab is validated against
    /// `loadedTabIDs` on every read.
    public var displayedManagedTab: ManagedWebTab? {
        guard let tab = activeTab else { return nil }
        if contentReadyTabIDs.contains(tab.id) {
            return loadedActiveManagedTab
        }
        if let heldID = heldDisplayTabID, heldID != tab.id,
           loadedTabIDs.contains(heldID), let held = managedTabs[heldID] {
            return held
        }
        // The active tab's WebView has not painted its first frame and
        // there is no previous tab to hold (the launch state, where the
        // command bar opens over an empty canvas, is exactly this).
        // Showing the fresh WebView here would flash its unpainted
        // background until the first load settles, so display nothing
        // and let the canvas placeholder (space theme) show instead.
        return nil
    }

    /// Loaded tabs that are currently warming in-window behind the visible canvas (e.g. the
    /// active tab while Display Hold keeps the previous tab or space backdrop on top, plus any
    /// Favorite grid tabs currently prewarming). Keeping them attached to `OpaqueWebHostNSView`
    /// at full viewport size ensures WebKit runs their initial load at foreground priority with
    /// real viewport dimensions instead of stalling under `window == nil` / `frame == .zero` /
    /// `inactiveSchedulingPolicy == .suspend`.
    public var warmingManagedTabs: [ManagedWebTab] {
        let displayedID = displayedManagedTab?.tabID
        var result: [ManagedWebTab] = []
        var seen: Set<UUID> = []

        if let active = loadedActiveManagedTab, active.tabID != displayedID {
            result.append(active)
            seen.insert(active.tabID)
        }

        if !prewarmingFavoriteTabIDs.isEmpty {
            for tab in sharedFavorites {
                guard prewarmingFavoriteTabIDs.contains(tab.id),
                      tab.id != displayedID,
                      !seen.contains(tab.id),
                      loadedTabIDs.contains(tab.id),
                      let managed = managedTabs[tab.id] else {
                    continue
                }
                result.append(managed)
                seen.insert(tab.id)
            }
        }
        return result
    }

    /// Imperative accessor that ensures the active tab's `ManagedWebTab` is instantiated.
    public var activeManagedTab: ManagedWebTab? {
        guard let tab = activeTab else { return nil }
        return ensureManagedTab(for: tab, in: activeSpace)
    }

    /// Called from lifecycle hooks (`onAppear` / `onChange`) outside `View.body` to instantiate the active tab's WebView.
    public func ensureActiveTabLoaded() {
        guard let tab = activeTab else { return }
        _ = ensureManagedTab(for: tab, in: activeSpace)
        if contentReadyTabIDs.contains(tab.id) {
            heldDisplayTabID = tab.id
        } else {
            scheduleDisplayHoldFallbackIfNeeded(for: tab.id)
        }
    }

    /// Schedules a bounded fallback release for Display Hold so a slow SPA or stalled subresource
    /// can never trap the active tab behind the placeholder/previous tab indefinitely.
    internal func scheduleDisplayHoldFallbackIfNeeded(for tabID: UUID) {
        guard !contentReadyTabIDs.contains(tabID),
              displayHoldReleaseTasks[tabID] == nil else {
            return
        }
        let timeout = displayHoldFallbackTimeout
        displayHoldReleaseTasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            self.displayHoldReleaseTasks.removeValue(forKey: tabID)
            guard self.loadedTabIDs.contains(tabID), !self.contentReadyTabIDs.contains(tabID) else { return }
            if self.activeTab?.id == tabID {
                self.markTabContentReady(tabID)
            }
        }
    }

    /// Called when WebKit commits the first HTML response. Reveals the tab after a short paint
    /// grace instead of blocking until every slow SPA subresource fires `didFinish`.
    internal func handleTabDidCommitNavigation(tabID: UUID) {
        guard !contentReadyTabIDs.contains(tabID) else { return }
        displayHoldReleaseTasks.removeValue(forKey: tabID)?.cancel()
        let grace = displayHoldCommitGrace
        displayHoldReleaseTasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.displayHoldReleaseTasks.removeValue(forKey: tabID)
            guard self.loadedTabIDs.contains(tabID) else { return }
            self.markTabContentReady(tabID)
        }
    }

    /// Records that a tab's WebView now has content to show (its first load committed/painted,
    /// finished, or failed, so the unpainted pre-load background is gone). If the tab is the
    /// active one it also becomes the held display tab, which ends any display hold in its favor.
    internal func markTabContentReady(_ tabID: UUID) {
        displayHoldReleaseTasks.removeValue(forKey: tabID)?.cancel()
        contentReadyTabIDs.insert(tabID)
        if tabID == activeTab?.id {
            heldDisplayTabID = tabID
        }
    }

    internal func handleTabDidFailLoad(tabID: UUID) {
        markTabContentReady(tabID)
    }

    public var activeURL: URL? {
        if let tab = activeTab, loadedTabIDs.contains(tab.id), let url = managedTabs[tab.id]?.runtime.url {
            return url
        }
        return activeTab?.url
    }

    public var activeHost: String? {
        URLResolver.host(for: activeURL)
    }

    public var activeURLString: String {
        activeURL?.absoluteString ?? activeTab?.urlString ?? ""
    }

    public var activeDRMService: DRMServiceMatch? {
        guard let match = MediaCompatibility.detectDRMService(for: activeURL) else { return nil }
        if dismissedDRMDomains.contains(match.domain) {
            return nil
        }
        return match
    }

    public func runtimeState(for tabID: UUID) -> TabRuntimeState? {
        guard loadedTabIDs.contains(tabID) else { return nil }
        return managedTabs[tabID]?.runtime
    }

    public func isTabLoaded(_ tabID: UUID) -> Bool {
        loadedTabIDs.contains(tabID)
    }

    // MARK: - WebView Lifecycle

    @discardableResult
    public func ensureManagedTab(for tab: BrowserTab, in space: Space) -> ManagedWebTab {
        if let existing = managedTabs[tab.id] {
            return existing
        }

        let resolvedProfileID = tab.isFavorite ? favoritesProfileID : space.profileID
        let managed = ManagedWebTab(
            tab: tab,
            space: space,
            profileID: resolvedProfileID,
            contentRuleLists: compiledContentRuleLists,
            adBlockSettings: adBlockSettings,
            compiledAdBlock: compiledAdBlockRules,
            darkModeSettings: darkModeSettings,
            useOverlayScrollbars: appearanceSettings.useOverlayScrollbars,
            webFontConfig: appearanceSettings.webFontConfig,
            experimentalSettings: experimentalSettings,
            bitwardenSettings: bitwardenSettings
        )

        managed.onMetadataChanged = { [weak self] tabID, title, urlString in
            self?.updateTabMetadata(tabID: tabID, title: title, urlString: urlString)
        }
        managed.onOpenNewTab = { [weak self] url, spaceID in
            self?.openTab(url: url, inSpaceID: spaceID, activate: true)
        }
        managed.onDidCommitNavigation = { [weak self] tabID, _ in
            self?.handleTabDidCommitNavigation(tabID: tabID)
        }
        managed.onDidFinishLoad = { [weak self] tabID, url in
            self?.handleTabDidFinishLoad(tabID: tabID, url: url)
        }
        managed.onDidFailLoad = { [weak self] tabID in
            self?.handleTabDidFailLoad(tabID: tabID)
        }
        managed.onFaviconChanged = { [weak self] tabID, iconURLString in
            self?.updateTabFavicon(tabID: tabID, iconURLString: iconURLString)
        }
        managed.onWebAuthnCreate = { [weak self] req in
            self?.handleWebAuthnCreate(req)
        }
        managed.onWebAuthnGet = { [weak self] req in
            self?.handleWebAuthnGet(req)
        }
        managed.onCredentialsSubmitted = { [weak self] url, host, title, username, password in
            self?.handleCredentialsSubmitted(url: url, host: host, title: title, username: username, password: password)
        }

        managedTabs[tab.id] = managed
        loadedTabIDs.insert(tab.id)
        if tab.id == activeTab?.id && !contentReadyTabIDs.contains(tab.id) {
            scheduleDisplayHoldFallbackIfNeeded(for: tab.id)
        }
        logBehavior("tabWebViewAttached", tabID: tab.id, spaceID: space.id, url: tab.urlString, title: tab.title)
        managed.setPageZoom(effectivePageZoom(forHost: URLResolver.host(for: tab.url)))
        return managed
    }

    /// Detaches a tab's WebView. `reason` names the path that decided the unload
    /// ("idleSleep", "manualSleepAll", "spaceSwitchSleep", "tabDeleted", …) and is
    /// recorded in the behavior log, so power decisions can be audited afterwards.
    internal func unloadWebView(for tabID: UUID, reason: String = "other") {
        if loadedTabIDs.contains(tabID) {
            let tab = tabForLog(tabID)
            logBehavior("tabWebViewDetached", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title, detail: reason)
        }
        if let managed = managedTabs.removeValue(forKey: tabID) {
            managed.teardown()
        }
        displayHoldReleaseTasks.removeValue(forKey: tabID)?.cancel()
        prewarmingFavoriteTabIDs.remove(tabID)
        loadedTabIDs.remove(tabID)
        contentReadyTabIDs.remove(tabID)
        lastAudibleAtByTabID.removeValue(forKey: tabID)
        silentBackgroundedTabIDs.remove(tabID)
        audibleSnapshotTabIDs.remove(tabID)
        sleepDisablerSnapshotTabIDs.remove(tabID)
        powerKeptLoggedTabIDs.remove(tabID)
    }

    internal func resumeActiveTabIfNeeded() {
        guard let id = activeTab?.id else { return }
        silentBackgroundedTabIDs.remove(id)
        touchLastAccessed(tabID: id, at: Date())
        managedTabs[id]?.setBackgroundPowerState(false, settings: experimentalSettings)
        managedTabs[id]?.setMediaPlaybackSuspended(false)
    }

    internal func updateTabMetadata(tabID: UUID, title: String?, urlString: String?) {
        var didChange = false
        var didChangeHost = false
        var didChangeURL = false
        var updatedTitle: String?
        var updatedURL: String?
        var tabSpaceID: UUID?

        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            tabSpaceID = activeSpaceID
            let previousHost = URLResolver.host(for: sharedFavorites[fIdx].url)
            if let title, !title.isEmpty, sharedFavorites[fIdx].title != title {
                sharedFavorites[fIdx].title = title
                if !sharedFavorites[fIdx].canResetToPinnedURL {
                    sharedFavorites[fIdx].pinnedTitle = title
                }
                didChange = true
            }
            if let urlString, !urlString.isEmpty, sharedFavorites[fIdx].urlString != urlString {
                sharedFavorites[fIdx].urlString = urlString
                didChange = true
                didChangeURL = true
                let nextHost = URLResolver.host(for: URL(string: urlString))
                didChangeHost = (previousHost != nextHost)
                if didChangeHost {
                    tabsAwaitingFaviconAfterHostChange.insert(tabID)
                }
            }
            updatedTitle = sharedFavorites[fIdx].title
            updatedURL = sharedFavorites[fIdx].urlString
        } else {
            for sIdx in spaces.indices {
                if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                    tabSpaceID = spaces[sIdx].id
                    let previousHost = URLResolver.host(for: spaces[sIdx].tabs[tIdx].url)
                    if let title, !title.isEmpty, spaces[sIdx].tabs[tIdx].title != title {
                        spaces[sIdx].tabs[tIdx].title = title
                        if (spaces[sIdx].tabs[tIdx].isPinned || spaces[sIdx].tabs[tIdx].isFavorite)
                            && !spaces[sIdx].tabs[tIdx].canResetToPinnedURL {
                            spaces[sIdx].tabs[tIdx].pinnedTitle = title
                        }
                        didChange = true
                    }
                    if let urlString, !urlString.isEmpty, spaces[sIdx].tabs[tIdx].urlString != urlString {
                        spaces[sIdx].tabs[tIdx].urlString = urlString
                        didChange = true
                        didChangeURL = true
                        let nextHost = URLResolver.host(for: URL(string: urlString))
                        didChangeHost = (previousHost != nextHost)
                        if didChangeHost {
                            tabsAwaitingFaviconAfterHostChange.insert(tabID)
                        }
                    }
                    updatedTitle = spaces[sIdx].tabs[tIdx].title
                    updatedURL = spaces[sIdx].tabs[tIdx].urlString
                    break
                }
            }
        }
        if didChange {
            scheduleSave()
        }
        if let urlString, !urlString.isEmpty {
            // Clear stale translation state when tab navigates to another URL
            if case .translated = tabTranslationStates[tabID] {
                tabTranslationStates[tabID] = .idle
            }
            tabDetectedLanguages.removeValue(forKey: tabID)
            if didChangeHost && activeTab?.id == tabID {
                dismissTransientPopovers()
            }
        }

        if let finalURL = updatedURL, !finalURL.isEmpty {
            if let managed = managedTabs[tabID] {
                let targetZoom = effectivePageZoom(forHost: URLResolver.host(for: URL(string: finalURL)))
                managed.setPageZoom(targetZoom)
            }
            recordHistory(
                title: updatedTitle ?? finalURL,
                urlString: finalURL,
                spaceID: tabSpaceID
            )
        }

        if didChangeURL, let finalURL = updatedURL, !finalURL.isEmpty {
            if tabID == activeTab?.id && isFindBarPresented {
                resetFindMatchCountsForContextChange()
            }
            // Label the transition with a store-initiated kind when one is pending
            // (back / forward / reload / typed); anything else arrived through the
            // page itself (link click, script, redirect chain).
            var transitionKind = "linkOrScript"
            if let pending = pendingNavigationKindByTabID.removeValue(forKey: tabID),
               Date().timeIntervalSince(pending.at) < 10 {
                transitionKind = pending.kind
            }
            logBehavior("navigation", tabID: tabID, spaceID: tabSpaceID, url: finalURL, title: updatedTitle, detail: transitionKind)
        }
    }

    internal func updateTabFavicon(tabID: UUID, iconURLString: String) {
        tabsAwaitingFaviconAfterHostChange.remove(tabID)
        guard !iconURLString.isEmpty else { return }
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            var didChange = false
            if sharedFavorites[fIdx].faviconURLString != iconURLString {
                sharedFavorites[fIdx].faviconURLString = iconURLString
                didChange = true
            }
            let tab = sharedFavorites[fIdx]
            let currentHost = URLResolver.host(for: tab.url)
            let homeHost = URLResolver.host(for: tab.homeURL)
            if tab.pinnedFaviconURLString == nil || (currentHost != nil && currentHost == homeHost) {
                if sharedFavorites[fIdx].pinnedFaviconURLString != iconURLString {
                    sharedFavorites[fIdx].pinnedFaviconURLString = iconURLString
                    didChange = true
                }
            }
            if didChange {
                scheduleSave()
            }
            return
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                var didChange = false
                if spaces[sIdx].tabs[tIdx].faviconURLString != iconURLString {
                    spaces[sIdx].tabs[tIdx].faviconURLString = iconURLString
                    didChange = true
                }
                let tab = spaces[sIdx].tabs[tIdx]
                if tab.isPinned || tab.isFavorite {
                    let currentHost = URLResolver.host(for: tab.url)
                    let homeHost = URLResolver.host(for: tab.homeURL)
                    if tab.pinnedFaviconURLString == nil || (currentHost != nil && currentHost == homeHost) {
                        if spaces[sIdx].tabs[tIdx].pinnedFaviconURLString != iconURLString {
                            spaces[sIdx].tabs[tIdx].pinnedFaviconURLString = iconURLString
                            didChange = true
                        }
                    }
                }
                if didChange {
                    scheduleSave()
                }
                return
            }
        }
    }

    internal func clearTabFaviconIfUnreported(tabID: UUID) {
        guard tabsAwaitingFaviconAfterHostChange.remove(tabID) != nil else { return }
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            if sharedFavorites[fIdx].faviconURLString != nil {
                sharedFavorites[fIdx].faviconURLString = nil
                scheduleSave()
            }
            return
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                if spaces[sIdx].tabs[tIdx].faviconURLString != nil {
                    spaces[sIdx].tabs[tIdx].faviconURLString = nil
                    scheduleSave()
                }
                return
            }
        }
    }

    // MARK: - Find in Page (Cmd+F / Cmd+G / Cmd+Shift+G)

    public func presentFindBar() {
        guard activeTab != nil else { return }
        dismissTransientPopovers()
        isCommandBarPresented = false
        isFindBarPresented = true
        findBarFocusRequestID += 1
        if !findBarQuery.isEmpty {
            runFindInPage(backwards: false)
        }
    }

    public func dismissFindBar() {
        findSearchTask?.cancel()
        findSearchTask = nil
        isFindBarPresented = false
        findMatchIndex = 0
        findTotalMatches = 0
        findHasExecuted = false
        loadedActiveManagedTab?.clearFindInPage()
        loadedActiveManagedTab?.focusWebView()
    }

    public func updateFindQuery(_ query: String) {
        findBarQuery = query
        findSearchTask?.cancel()
        if query.isEmpty {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = false
            loadedActiveManagedTab?.clearFindInPage()
            return
        }
        findSearchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            await self.executeFindInPage(query: query, backwards: false)
        }
    }

    public func findNextInPage() {
        if !isFindBarPresented {
            presentFindBar()
            return
        }
        runFindInPage(backwards: false)
    }

    public func findPreviousInPage() {
        if !isFindBarPresented {
            presentFindBar()
            return
        }
        runFindInPage(backwards: true)
    }

    internal func resetFindMatchCountsForContextChange() {
        findSearchTask?.cancel()
        findMatchIndex = 0
        findTotalMatches = 0
        findHasExecuted = false
    }

    private func runFindInPage(backwards: Bool) {
        let query = findBarQuery
        findSearchTask?.cancel()
        guard !query.isEmpty else {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = false
            loadedActiveManagedTab?.clearFindInPage()
            return
        }
        findSearchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeFindInPage(query: query, backwards: backwards)
        }
    }

    private func executeFindInPage(query: String, backwards: Bool) async {
        guard let managed = loadedActiveManagedTab else {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = true
            return
        }
        let result = await managed.findInPage(query: query, backwards: backwards)
        guard !Task.isCancelled, findBarQuery == query else { return }
        findMatchIndex = result.currentIndex
        findTotalMatches = result.totalMatches
        findHasExecuted = true
    }
}
