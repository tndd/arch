import AppKit
import Foundation
import Observation
import SwiftUI
@preconcurrency import Translation
@preconcurrency import WebKit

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
    /// Named per-tab isolated session containers (`WKWebsiteDataStore(forIdentifier:)`, #92).
    public var sessionProfiles: [TabSessionProfile] = []
    public var isSidebarVisible: Bool = true
    public var sidebarWidth: CGFloat = 224
    /// True while the main window is in native macOS fullscreen (transient, not persisted).
    public var isFullScreen: Bool = false
    /// True while the floating hover sidebar is shown on the left edge in compact or fullscreen mode (transient).
    public var isSidebarPeekVisible: Bool = false

    /// True when the sidebar is collapsed (compact mode),
    /// where the WebView expands edge-to-edge and hovering the left edge reveals the floating sidebar.
    public var isCompactSidebarMode: Bool {
        !isSidebarVisible
    }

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
    /// Faint placeholder animal name suggested for a newly created folder while inline renaming (#88).
    public var inlineFolderPlaceholderName: String?
    /// When set, the corresponding tab row renders an inline auto-focused text field (#74).
    public var inlineRenamingTabID: UUID?

    /// Multi-selected sidebar tab IDs for Shift-range / Cmd-toggle bulk drag & folder moves (#73).
    public var selectedTabIDs: Set<UUID> = []
    /// Anchor tab ID used as the starting point for Shift-click range selection (#73).
    public var selectionAnchorTabID: UUID?

    public var isHistoryDrawerPresented: Bool = false {
        didSet {
            if oldValue != isHistoryDrawerPresented && activeLibrarySection == .history {
                deferHistoryDrawerTitles()
            }
        }
    }
    @ObservationIgnored internal var deferredDrawerTitles: [UUID: String] = [:]
    @ObservationIgnored internal var drawerTitleTask: Task<Void, Never>?
    @ObservationIgnored internal var drawerTitleDeadline = ContinuousClock.now
    public var activeLibrarySection: LibrarySection = .spaces
    /// コマンドバーの履歴モードからフル履歴ドロワーへ検索語を引き継ぐためのワンショット初期クエリ (#158)。
    public var pendingHistorySearchQuery: String? = nil
    public var isSiteControlPresented: Bool = false
    public var siteControlActiveTab: SiteControlTab = .overview
    /// スペースの追加・削除・名前変更・色変更でのみ増加するカウンタ（タブ更新による履歴ビュー再評価を遮断、#157）。
    public var spacesThemeRevision: Int = 0
    /// LIFO stack of recently closed tabs for `⌘⇧T` Reopen Closed Tab (#81). Runtime-only.
    public var closedTabStack: [ClosedTabRecord] = []
    public static let maxClosedTabStackCount = 30

    public var adBlockSettings: AdBlockSettings
    public var darkModeSettings: DarkModeSettings
    /// 全体と共通に戻したサイトの、直前までの専用の色調。保存はしない。
    @ObservationIgnored
    internal var discardedSiteThemes: [String: DarkModeSiteConfig] = [:]
    /// 入力中のカスタム CSS を、止まってからページへ反映するための予約。
    @ObservationIgnored internal var pendingCustomCSSApply: Task<Void, Never>?
    public var appearanceSettings: AppearanceSettings
    public var powerSettings: PowerSettings
    /// 閲覧履歴とアーカイブ。
    public let history: BrowsingHistory
    /// Bitwarden の保管庫とパスキー。
    public let vault: CredentialVault
    /// ページの言語判定と翻訳。
    public let translator: PageTranslator
    public var experimentalSettings: ExperimentalEngineSettings
    public var spiSafeModeRevision: Int = 0
    public var systemPowerProfile: SystemPowerProfile = SystemPowerProfile()
    public var siteZoomLevels: [String: Double]
    public var compiledRuleCount: Int = 0
    public var isSystemDarkMode: Bool = BrowserStore.detectSystemDarkMode()

    public var toastMessage: String?
    public var toastActionTitle: String?
    @ObservationIgnored
    internal var toastActionHandler: (@MainActor () -> Void)?
    public var downloads: [DownloadItem] = []
    @ObservationIgnored
    public let downloadManager: BrowserDownloadManager = BrowserDownloadManager()
    public var updateCheckResult: UpdateCheckResult?
    public var isCheckingForUpdates: Bool = false
    public var dismissedDRMDomains: Set<String> = []

    /// Tracks which tab IDs currently have live WKWebViews in memory (for Arc-style pinned tab sleep indicator).
    public var loadedTabIDs: Set<UUID> = []
    /// Tabs currently muted by the user via the speaker indicator or context menu (#82). Runtime-only.
    public var mutedTabIDs: Set<UUID> = []

    /// Tabs whose WebView has settled content to show (its first load finished or failed,
    /// so the unpainted pre-load background is gone). Runtime only, never persisted.
    public var contentReadyTabIDs: Set<UUID> = []
    /// Favorite tabs currently being prewarmed in-window behind the visible canvas.
    /// Runtime only, never persisted.
    public var prewarmingFavoriteTabIDs: Set<UUID> = []
    /// Warm-and-Freeze (#162) により `_suspendPage:` で凍結待機中のタイル ID 集合（実行時のみ）。
    public var warmFrozenTabIDs: Set<UUID> = []
    /// The most recent active tab known to have content to show. `displayedManagedTab`
    /// keeps it on screen while a newly selected tab's WebView is still loading its first
    /// page. Runtime only, never persisted.
    @ObservationIgnored
    internal var heldDisplayTabID: UUID?
    @ObservationIgnored
    internal var favoritePrewarmTask: Task<Void, Never>?
    @ObservationIgnored
    internal var hoverPrewarmTask: Task<Void, Never>?
    @ObservationIgnored
    internal var hoveredFavoriteTabID: UUID?
    /// ホバー先読みが発火するまでの連続ホバー滞在時間 (#162)。
    internal var hoverPrewarmDelay: Duration = .milliseconds(100)
    /// 暖気時の `didFinish` 後に SPA ハイドレーション完了を待つ標準猶予時間 (#162)。
    internal var postFinishHydrationSettleDelay: Duration = .seconds(3)
    /// 凍結前に画面と通信が収まるのを待つ上限・確認の間隔・静かだとみなす時間。
    internal var favoriteSettleTimeout: Duration = .seconds(60)
    internal var favoriteSettlePollInterval: Duration = .seconds(1)
    internal var favoriteNetworkQuietDuration: Duration = .milliseconds(1500)
    internal var favoriteScreenStableDuration: Duration = .seconds(2)
    /// 使用済みタイルを非表示にしてから凍結待機へ戻すまでの待機時間（秒、#162）。
    internal var favoriteRefreezeIdleInterval: TimeInterval = 2 * 60
    @ObservationIgnored
    internal let allowsAutomaticFavoritePrewarm: Bool
    /// Brief paint grace after `didCommit` before revealing a newly loaded tab.
    internal var displayHoldCommitGrace: Duration = .milliseconds(120)
    /// Upper bound for Display Hold on a cold tab before revealing the live WebView anyway.
    internal var displayHoldFallbackTimeout: Duration = .milliseconds(1500)
    /// Grace period before automatic Deep Page Suspend fires after switching away from a tab (#64).
    public var deepSuspendGraceDelay: Duration = WebKitSPI.defaultDeepSuspendGraceDelay

    /// Monotonic per-tab pulse counters incremented whenever a tab's state changes
    /// (opened in background/foreground, navigated, reloaded, pinned/moved, slept, etc.)
    /// so sidebar rows and favorite grid tiles reliably trigger a visual pulse every time.
    public var tabPulseTokens: [UUID: Int] = [:]
    /// Tabs currently within their active pulse window (~1.05s), used so newly mounted rows
    /// pulse on appear while stale rows scrolled into view later never replay old pulses.
    public var activeTabPulseIDs: Set<UUID> = []
    /// Alias preserved for compatibility with existing callers/tests.
    public var backgroundOpenedTabPulseIDs: Set<UUID> {
        activeTabPulseIDs
    }

    @ObservationIgnored
    internal var tabPulseTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored
    internal var lastTabPulseAt: [UUID: ContinuousClock.Instant] = [:]

    /// Emits a visual pulse on the sidebar row or favorite grid tile for `tabID`.
    /// Pass `coalesceInterval` for rapid lifecycle bursts (such as redirects or `didCommit` +
    /// URL KVO arriving together) so a single transition produces one clean pulse.
    public func triggerTabPulse(
        _ tabID: UUID,
        duration: Duration = .milliseconds(1050),
        coalesceInterval: Duration = .zero
    ) {
        let now = ContinuousClock.now
        if coalesceInterval > .zero,
           let last = lastTabPulseAt[tabID],
           now - last < coalesceInterval {
            return
        }
        lastTabPulseAt[tabID] = now
        tabPulseTokens[tabID, default: 0] += 1
        activeTabPulseIDs.insert(tabID)
        tabPulseTasks[tabID]?.cancel()
        tabPulseTasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.activeTabPulseIDs.remove(tabID)
            self.tabPulseTasks[tabID] = nil
        }
    }

    public func tabPulseToken(for tabID: UUID) -> Int {
        tabPulseTokens[tabID] ?? 0
    }

    public func isTabPulseActive(_ tabID: UUID) -> Bool {
        activeTabPulseIDs.contains(tabID)
    }

    public func triggerBackgroundTabPulse(_ tabID: UUID, duration: Duration = .milliseconds(1050)) {
        triggerTabPulse(tabID, duration: duration)
    }

    internal func clearTabPulseState(for tabID: UUID) {
        tabPulseTasks.removeValue(forKey: tabID)?.cancel()
        activeTabPulseIDs.remove(tabID)
        tabPulseTokens.removeValue(forKey: tabID)
        lastTabPulseAt.removeValue(forKey: tabID)
    }

    internal var backgroundVideoID: UUID?
    internal var videoMinimized = false
    internal var videoPinned = false
    internal var videoAspect: CGFloat = 16.0 / 9
    @ObservationIgnored internal weak var videoDock: NSView?
    @ObservationIgnored internal var videoPanel: VideoPanel?
    @ObservationIgnored internal var videoPanelTask: Task<Void, Never>?
    @ObservationIgnored
    internal var tabActivity = TabActivityTable()
    @ObservationIgnored
    internal var suspendedPages = SuspendedPageStates()
    @ObservationIgnored
    internal var managedTabs: [UUID: ManagedWebTab] = [:]
    /// Mirrors NSApplication activation state, maintained by `handleAppWillResignActive` /
    /// `handleAppDidBecomeActive`, so the idle monitor can re-background the visible tab
    /// while the app is inactive.
    @ObservationIgnored
    internal var isAppActive = true
    /// Mirrors display wake state (`NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification`).
    @ObservationIgnored
    internal var isScreenAwake = true
    /// Mirrors console session active state (screen lock / Fast User Switching).
    @ObservationIgnored
    internal var isUserSessionActive = true
    /// Mirrors whether at least one browser main window is currently unoccluded and unminiaturized.
    @ObservationIgnored
    internal var hasVisibleMainWindow = true
    /// Tracks the previous composite foreground visibility to avoid redundant pause/resume transitions.
    @ObservationIgnored
    internal var lastForegroundVisible = true

    /// True only when Arch is active, has an open unoccluded window, and the Mac's display & user session are awake.
    public var isBrowserForegroundVisible: Bool {
        isAppActive && !stoppedTabsForWindowClose && isScreenAwake && isUserSessionActive && hasVisibleMainWindow
    }
    internal var isFullScreenTransitionInProgress: Bool = false
    /// Multi-step post-activation visibility check that rescues fullscreen windows when macOS
    /// delivers `appDidBecomeActive` before the Space slide updates `occlusionState` (#97).
    @ObservationIgnored
    internal var activationVisibilityRecoveryTask: Task<Void, Never>?
    /// Append-only behavior log ("strong history") writer. The log files live next to
    /// state.json in a `BehaviorLog/` folder. Runtime wiring only; events are recorded
    /// through `logBehavior`, which honors `powerSettings.behaviorLogEnabled`.
    @ObservationIgnored
    internal let behaviorLogger: BehaviorLogger
    internal var responseTimingID: UUID?
    /// 通信診断でフィルター比較のために一時的に AdBlock ルールを外しているタブ ID (#137)。
    internal var responseTimingFilterBypassedTabID: UUID?
    @ObservationIgnored internal var responseTimingOrigin: String?
    @ObservationIgnored internal var responseTimingTask: Task<Void, Never>?
    /// Background watchdog that writes `mainThreadHang` / `mainThreadStall` events into
    /// `behaviorLogger` if the main thread blocks while the browser window is foregrounded (#97).
    @ObservationIgnored
    nonisolated(unsafe) internal var hangWatchdog: MainThreadHangWatchdog?
    /// 停止監視が窓の現状を見るための取得元。テストで差し替える。
    @ObservationIgnored
    internal var browserWindowsProvider: @MainActor () -> [NSWindow] = { NSApp?.windows ?? [] }
    /// Why the app is terminating: "normal", or "sleepQuit" when `handleSystemWillSleep`
    /// initiated the quit. Read by `logAppTerminating`. Runtime only.
    @ObservationIgnored
    internal var terminationDetail = "normal"
    /// Number of main windows currently on screen, maintained by
    /// `handleMainWindowAppeared` / `handleMainWindowDisappeared` (wired to
    /// `MainWindowView`'s appear/disappear). Runtime only.
    @ObservationIgnored
    public internal(set) var openMainWindowCount = 0
    /// True after the last window closed and every loaded tab was stopped
    /// (`stopAllTabsForWindowClose`); the next window appearance resumes the visible
    /// tab. Runtime only.
    @ObservationIgnored
    public internal(set) var stoppedTabsForWindowClose = false
    @ObservationIgnored
    internal var compiledContentRuleLists: [WKContentRuleList] = []
    @ObservationIgnored
    internal var compiledAdBlockRules: CompiledAdBlockRules
    @ObservationIgnored
    internal let tabScriptTemplates = TabUserScriptTemplateCache()
    @ObservationIgnored
    internal let stateFileURL: URL
    /// 広告ルールの起動時キャッシュの保存先。nil はアプリ共通の置き場。
    @ObservationIgnored
    public let adBlockManifestCacheURL: URL?
    /// 削除済みだがサイトデータを消し終えていないプロファイル。
    @ObservationIgnored
    internal var pendingWebsiteDataRemovals: Set<UUID> = []
    /// サイトデータの削除処理。nil（テストの既定）なら消さずに記録だけ残す。
    @ObservationIgnored
    internal var websiteDataRemover: (@MainActor (UUID) async throws -> Void)?
    @ObservationIgnored
    internal var stateSaveDebouncer = SaveDebouncer(quietDelay: 1.5)
    /// 広告ルールの作り直しの通し番号。古い結果が後から届いても上書きさせない。
    @ObservationIgnored
    internal var adBlockCompileGeneration = 0
    @ObservationIgnored
    internal var saveWorkItem: DispatchWorkItem?
    @ObservationIgnored
    internal var toastTask: Task<Void, Never>?
    @ObservationIgnored
    internal var tabsAwaitingFaviconAfterHostChange: Set<UUID> = []
    @ObservationIgnored
    nonisolated(unsafe) internal var idleSleepMonitorTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) internal var systemPowerMonitor: SystemPowerMonitor?
    @ObservationIgnored
    nonisolated(unsafe) internal var appearanceObserver: NSObjectProtocol?

    deinit {
        hangWatchdog?.stop()
        idleSleepMonitorTask?.cancel()
        systemPowerMonitor?.stop()
        if let appearanceObserver {
            DistributedNotificationCenter.default().removeObserver(appearanceObserver)
        }
    }

    public init(stateFileURL: URL? = nil, enableWebKitCompilation: Bool = true) {
        let resolvedURL = stateFileURL ?? Self.defaultStateFileURL()
        self.stateFileURL = resolvedURL
        // 保存先を差し替えた起動（テストや検証）は、アプリのキャッシュを上書きしない (#182)。
        self.adBlockManifestCacheURL = stateFileURL?.deletingLastPathComponent()
            .appendingPathComponent("adblock-manifest.json")
        self.history = BrowsingHistory(
            fileURL: resolvedURL.deletingLastPathComponent().appendingPathComponent("history.json")
        )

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
            unusableStateBackup = Self.backupUnusableFile(at: resolvedURL)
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
            self.sessionProfiles = loaded.sessionProfiles
            self.isSidebarVisible = loaded.isSidebarVisible
            self.sidebarWidth = CGFloat(min(380, max(180, loaded.sidebarWidth)))
            initialAdBlock = loaded.adBlockSettings
            self.adBlockSettings = initialAdBlock
            self.darkModeSettings = loaded.darkModeSettings
            self.appearanceSettings = loaded.appearanceSettings
            self.translator = PageTranslator(settings: loaded.translationSettings)
            self.powerSettings = loaded.powerSettings
            self.experimentalSettings = loaded.experimentalSettings
            self.vault = CredentialVault(settings: loaded.bitwardenSettings)
            self.siteZoomLevels = loaded.siteZoomLevels
            self.pendingWebsiteDataRemovals = Set(loaded.pendingWebsiteDataRemovals)
        } else {
            let defaults = Self.makeDefaultSpaces()
            self.spaces = defaults
            self.activeSpaceID = defaults[0].id
            self.sharedFavorites = Self.makeDefaultSharedFavorites()
            self.favoritesProfileID = defaults[0].profileID
            self.sessionProfiles = []
            self.isSidebarVisible = true
            self.sidebarWidth = 224
            initialAdBlock = AdBlockSettings()
            self.adBlockSettings = initialAdBlock
            self.darkModeSettings = DarkModeSettings()
            self.appearanceSettings = AppearanceSettings()
            self.translator = PageTranslator(settings: TranslationSettings())
            self.powerSettings = PowerSettings()
            self.experimentalSettings = ExperimentalEngineSettings()
            self.vault = CredentialVault(settings: BitwardenSettings())
            self.siteZoomLevels = [:]
        }

        self.behaviorLogger = BehaviorLogger(
            directory: resolvedURL.deletingLastPathComponent()
                .appendingPathComponent("BehaviorLog", isDirectory: true)
        )
        self.allowsAutomaticFavoritePrewarm = enableWebKitCompilation
        if enableWebKitCompilation {
            self.websiteDataRemover = { try await WKWebsiteDataStore.remove(forIdentifier: $0) }
        }

        // The bundled rule build (~150k rules) takes seconds, so it must
        // not run synchronously here: the launch task below builds and
        // compiles the rules in the background via `recompileAdBlocker`
        // and applies the result to every managed tab when it lands.
        // Until then the store carries the empty placeholder.
        self.compiledAdBlockRules = .empty
        self.compiledRuleCount = 0
        history.host = self
        vault.host = self
        translator.host = self

        if let backup = unusableStateBackup {
            logBehavior(
                "stateLoadFailed",
                detail: "state.json was unusable; original preserved as \(backup.lastPathComponent)"
            )
        }

        if let backup = history.unusableFileBackup {
            logBehavior(
                "historyLoadFailed",
                detail: "history.json was unusable; original preserved as \(backup.lastPathComponent)"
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

        self.downloadManager.onItemsChanged = { [weak self] items in
            self?.downloads = items
        }
        self.downloadManager.onDownloadCompleted = { [weak self] item in
            guard let self else { return }
            self.logBehavior("downloadCompleted", url: item.sourceURL?.absoluteString, detail: item.filename)
            self.showToast(L10n.tr("ダウンロード完了: \(item.filename)"), actionTitle: L10n.tr("Finderで表示")) { [weak self] in
                self?.revealDownloadInFinder(id: item.id)
            }
        }
        self.downloadManager.onDownloadFailed = { [weak self] item, reason in
            guard let self else { return }
            self.logBehavior("downloadFailed", url: item.sourceURL?.absoluteString, detail: "\(item.filename): \(reason)")
            self.showToast(L10n.tr("ダウンロード失敗: \(item.filename)"))
        }

        if enableWebKitCompilation {
            let logger = self.behaviorLogger
            self.hangWatchdog = MainThreadHangWatchdog { elapsedMs, crumb, isOngoing in
                let kind = isOngoing ? "mainThreadHang" : "mainThreadStall"
                logger.log(kind: kind, detail: "elapsedMs=\(elapsedMs) ongoing=\(isOngoing) crumb=\(crumb)")
            }
            Task { @MainActor [weak self] in
                self?.warmActiveWebsiteDataStores()
                await self?.recompileAdBlocker(reloadActive: false)
                self?.scheduleFavoritePrewarmIfNeeded(initialDelay: .milliseconds(350))
                self?.history.prewarm()
                await self?.removeUnusedWebsiteData()
                self?.archiveStaleFlowTabs()
            }
            syncIdleSleepMonitorState()
            syncHangWatchdogState()
            startSystemAppearanceObserver()
            startSystemPowerMonitor()
            let restoredTabCount = sharedFavorites.count + spaces.reduce(0) { $0 + $1.tabs.count }
            logBehavior("appLaunched", detail: "spaces=\(spaces.count) tabs=\(restoredTabCount) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) masterSPI=\(experimentalSettings.masterSPIEnabled)")
        }
    }
}
