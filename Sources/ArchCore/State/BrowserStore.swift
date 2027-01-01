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
    case downloads = "ダウンロード"
    case activity = "アクティビティ"
    public var id: String { rawValue }
}

public enum SiteControlTab: String, CaseIterable, Identifiable, Sendable {
    case overview = "Site"
    case darkMode = "Dark"
    case adBlock = "AdBlock"
    case passwords = "Passwords"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .overview: return L10n.string("siteControl.overview")
        case .passwords: return L10n.string("siteControl.passwords")
        case .adBlock: return L10n.string("siteControl.adBlock")
        case .darkMode: return L10n.string("siteControl.darkMode")
        }
    }

    public var iconName: String {
        switch self {
        case .overview: return "globe"
        case .passwords: return "key.fill"
        case .adBlock: return "shield.lefthalf.filled"
        case .darkMode: return "circle.lefthalf.filled"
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
    let token: UUID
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
    public var history: [HistoryEntry] = []
    /// Monotonic counter incremented whenever `history` changes so UI indices rebuild in O(1) trigger checks (#145).
    public var historyRevision: Int = 0
    /// メモリ圧迫時は履歴が更新されるまで非表示パネルを再構築しない。
    internal var suppressedHistoryPreparationRevision: Int?
    /// スペースの追加・削除・名前変更・色変更でのみ増加するカウンタ（タブ更新による履歴ビュー再評価を遮断、#157）。
    public var spacesThemeRevision: Int = 0
    /// ドロワーを閉じても保持されるタブ別の履歴タイムライン解析キャッシュ（Cmd+Y 即時展開＆タブ切替揮発防止、#157）。
    @ObservationIgnored
    internal var historyTimelineCaches: [HistoryPanelSubTab: CachedHistoryTimeline] = [:]
    @ObservationIgnored
    internal var historyPrewarmTask: Task<Void, Never>?
    @ObservationIgnored
    internal var historyPreparation: (key: HistorySourceKey, task: Task<Void, Never>)?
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
    public var translationSettings: TranslationSettings
    public var powerSettings: PowerSettings
    public var experimentalSettings: ExperimentalEngineSettings
    public var bitwardenSettings: BitwardenSettings
    public var spiSafeModeRevision: Int = 0
    public var systemPowerProfile: SystemPowerProfile = SystemPowerProfile()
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
    /// Per-tab scheduled Display Hold release tasks (brief post-commit paint grace +
    /// bounded fallback timeout so a slow SPA or cancelled navigation can never hold forever).
    @ObservationIgnored
    internal var displayHoldReleaseTasks: [UUID: Task<Void, Never>] = [:]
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
    @ObservationIgnored
    internal var favoriteSettleTasks: [UUID: Task<Void, Never>] = [:]
    /// 待っても収まらなかったタイルと、その時刻。すぐには確認し直さない。
    @ObservationIgnored
    internal var favoriteSettleFailedAt: [UUID: Date] = [:]
    /// タイルの本文が出るまでの時間を測っているタスク。
    @ObservationIgnored
    internal var tileLoadMeasureTasks: [UUID: Task<Void, Never>] = [:]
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

    /// On-device Apple Translation framework state
    public var translationConfiguration: TranslationSession.Configuration?
    public var tabTranslationStates: [UUID: PageTranslationStatus] = [:]
    public var tabDetectedLanguages: [UUID: String] = [:]
    public var isTranslationPopoverPresented: Bool = false
    /// Monotonic token incremented once when a foreign-language page finishes loading under
    /// `.iconOnly` mode so the URL bar translate icon glows once to draw attention (#87).
    public var translationIconFlashToken: Int = 0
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
    public var dismissedPromptDomains: Set<String> = []

    @ObservationIgnored
    private var tabPulseTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored
    private var lastTabPulseAt: [UUID: ContinuousClock.Instant] = [:]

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

    @ObservationIgnored
    internal var translationQueue: [PendingTranslationJob] = []
    @ObservationIgnored
    internal var runningTranslationJob: PendingTranslationJob?
    /// タブごとの翻訳の通し番号。ページ移動や再依頼のあとに、古い翻訳を書き込ませない。
    @ObservationIgnored
    internal var translationTokens: [UUID: UUID] = [:]
    internal var backgroundVideoID: UUID?
    internal var videoMinimized = false
    internal var videoPinned = false
    internal var videoAspect: CGFloat = 16.0 / 9
    @ObservationIgnored internal weak var videoDock: NSView?
    @ObservationIgnored internal var videoPanel: VideoPanel?
    @ObservationIgnored internal var videoPanelTask: Task<Void, Never>?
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
    private var lastForegroundVisible = true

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
    /// Background tabs whose CSS/Web animations were frozen by the 5-minute staged power step.
    @ObservationIgnored
    internal var stagedAnimationFrozenTabIDs: Set<UUID> = []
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
    internal let tabScriptTemplates = TabUserScriptTemplateCache()
    @ObservationIgnored
    internal let stateFileURL: URL
    @ObservationIgnored
    internal let historyFileURL: URL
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
    @ObservationIgnored
    internal var historySaveDebouncer = SaveDebouncer(quietDelay: 2)
    /// 広告ルールの作り直しの通し番号。古い結果が後から届いても上書きさせない。
    @ObservationIgnored
    internal var adBlockCompileGeneration = 0
    @ObservationIgnored
    internal var saveWorkItem: DispatchWorkItem?
    @ObservationIgnored
    internal var historySaveWorkItem: DispatchWorkItem?
    @ObservationIgnored
    internal var toastTask: Task<Void, Never>?
    @ObservationIgnored
    internal var tabsAwaitingFaviconAfterHostChange: Set<UUID> = []
    @ObservationIgnored
    nonisolated(unsafe) internal var idleSleepMonitorTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) internal var systemPowerMonitor: SystemPowerMonitor?
    @ObservationIgnored
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?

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
        self.historyFileURL = resolvedURL.deletingLastPathComponent().appendingPathComponent("history.json")
        // 保存先を差し替えた起動（テストや検証）は、アプリのキャッシュを上書きしない (#182)。
        self.adBlockManifestCacheURL = stateFileURL?.deletingLastPathComponent()
            .appendingPathComponent("adblock-manifest.json")
        let historyLoad = Self.loadHistory(from: self.historyFileURL)
        self.history = historyLoad.entries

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
            self.translationSettings = loaded.translationSettings
            self.powerSettings = loaded.powerSettings
            self.experimentalSettings = loaded.experimentalSettings
            self.bitwardenSettings = loaded.bitwardenSettings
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

        if let backup = unusableStateBackup {
            logBehavior(
                "stateLoadFailed",
                detail: "state.json was unusable; original preserved as \(backup.lastPathComponent)"
            )
        }

        if let backup = historyLoad.backup {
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
            self.showToast("ダウンロード完了: \(item.filename)", actionTitle: "Finderで表示") { [weak self] in
                self?.revealDownloadInFinder(id: item.id)
            }
        }
        self.downloadManager.onDownloadFailed = { [weak self] item, reason in
            guard let self else { return }
            self.logBehavior("downloadFailed", url: item.sourceURL?.absoluteString, detail: "\(item.filename): \(reason)")
            self.showToast("ダウンロード失敗: \(item.filename)")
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
                self?.prewarmHistoryTimelineCache()
                await self?.removeUnusedWebsiteData()
            }
            syncIdleSleepMonitorState()
            syncHangWatchdogState()
            startSystemAppearanceObserver()
            startSystemPowerMonitor()
            let restoredTabCount = sharedFavorites.count + spaces.reduce(0) { $0 + $1.tabs.count }
            logBehavior("appLaunched", detail: "spaces=\(spaces.count) tabs=\(restoredTabCount) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) masterSPI=\(experimentalSettings.masterSPIEnabled)")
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
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        dismissTransientPopovers()
        isAppActive = false
        recordDiagnosticBreadcrumb("appWillResignActive")
        logBehavior("appWillResignActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "appResignActive")
    }

    public func handleScreensDidSleep() {
        guard isScreenAwake else { return }
        isScreenAwake = false
        logBehavior("screensDidSleep", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "screensDidSleep")
    }

    public func handleSystemDidWake() {
        recordDiagnosticBreadcrumb("systemDidWake")
        logBehavior("systemDidWake", tabID: activeTab?.id, spaceID: activeSpaceID,
                    detail: "screen=\(isScreenAwake) session=\(isUserSessionActive) active=\(NSApp?.isActive ?? false)")
        // クラムシェル復帰では didWake が screensDidWake より先着することがあるため、
        // 画面・セッション復帰後まで取りこぼさないよう再確認タスクも予約する (#122)。
        guard !stoppedTabsForWindowClose, !isFullScreenTransitionInProgress, let app = NSApp else { return }
        if app.isActive {
            isAppActive = true
            if isUserSessionActive && isScreenAwake {
                hasVisibleMainWindow = Self.hasLiveVisibleBrowserWindow(in: app.windows, allowActiveKeyFallback: true)
                reconcileForegroundVisibility(reason: "systemDidWake")
            }
            scheduleActivationVisibilityRecoveryIfNeeded()
        }
    }

    public func handleScreensDidWake() {
        guard !isScreenAwake else { return }
        isScreenAwake = true
        logBehavior("screensDidWake", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "screensDidWake")
    }

    public func handleSessionDidResignActive() {
        guard isUserSessionActive else { return }
        isUserSessionActive = false
        logBehavior("sessionDidResignActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "sessionResignActive")
    }

    public func handleSessionDidBecomeActive() {
        guard !isUserSessionActive else { return }
        isUserSessionActive = true
        logBehavior("sessionDidBecomeActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: "sessionBecomeActive")
    }

    public func handleMainWindowOcclusionChanged(isVisible: Bool) {
        if isVisible {
            activationVisibilityRecoveryTask?.cancel()
            activationVisibilityRecoveryTask = nil
        }
        guard hasVisibleMainWindow != isVisible else { return }
        hasVisibleMainWindow = isVisible
        recordDiagnosticBreadcrumb(isVisible ? "windowVisible" : "windowOccluded")
        logBehavior(isVisible ? "windowVisible" : "windowOccluded", tabID: activeTab?.id, spaceID: activeSpaceID)
        reconcileForegroundVisibility(reason: isVisible ? "windowVisible" : "windowOccluded")
    }

    public func handleFullScreenTransitionChanged(inProgress: Bool) {
        isFullScreenTransitionInProgress = inProgress
        if !inProgress { refreshVideoPanel() }
        syncHangWatchdogState()
    }

    /// Unified foreground/background power transition driven by app activation, display sleep,
    /// screen lock, window occlusion, and last-window-close state. Preserves the audible tab grace exemption.
    // アプリの切替・画面消灯・Space移動だけで選択タブを深い休眠に入れない。
    internal var inactiveWindowSettings: ExperimentalEngineSettings {
        var settings = effectiveExperimentalSettings
        settings.enableDeepPageSuspend = false
        return settings
    }

    internal func reconcileForegroundVisibility(reason: String) {
        let nowVisible = isBrowserForegroundVisible
        let previousVisible = lastForegroundVisible
        lastForegroundVisible = nowVisible

        if !nowVisible {
            syncHangWatchdogState()
            guard !stoppedTabsForWindowClose else { return }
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
            managed.setBackgroundPowerState(true, settings: inactiveWindowSettings, isAudible: audible)
        } else {
            syncHangWatchdogState()
            if !previousVisible {
                resumeActiveTabIfNeeded()
            }
        }
    }

    /// Called when macOS is about to sleep. With `quitOnSystemSleep` on, Arch terminates through
    /// the normal path (applicationWillTerminate → saveImmediately), so nothing stays resident
    /// across sleep / DarkWake cycles and tabs restore on next launch.
    public func handleSystemWillSleep() {
        recordDiagnosticBreadcrumb("systemWillSleep")
        logBehavior("systemWillSleep", detail: powerSettings.quitOnSystemSleep ? "willQuit" : "settingOff")
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        cancelFavoritePrewarm()
        cancelHoverPrewarm()
        guard powerSettings.quitOnSystemSleep else {
            // 終了しない設定の場合も、スリープ前に状態を書き出し保留タスクを整理して復帰時の不整合を抑える (#122)。
            saveImmediately()
            return
        }
        terminationDetail = "sleepQuit"
        saveImmediately()
        behaviorLogger.close()
        NSApp.terminate(nil)
    }

    /// Returns true if any non-panel, non-settings browser window is currently visible,
    /// unminiaturized, and either reports `.visible` occlusion OR is actively key/main while
    /// the app is foregrounded (covers macOS 15 fullscreen Space-return occlusion lag, #97).
    public static func hasLiveVisibleBrowserWindow(
        in windows: [NSWindow],
        allowActiveKeyFallback: Bool = false
    ) -> Bool {
        windows.contains { win in
            guard !(win is NSPanel),
                  win.frameAutosaveName != "ArchSettingsWindow",
                  win.isVisible,
                  !win.isMiniaturized else {
                return false
            }
            if win.occlusionState.contains(.visible) {
                return true
            }
            return allowActiveKeyFallback && (win.isKeyWindow || win.isMainWindow)
        }
    }

    public func handleAppDidBecomeActive() {
        isAppActive = true
        recordDiagnosticBreadcrumb("appDidBecomeActive")
        if !hasVisibleMainWindow, !stoppedTabsForWindowClose,
           Self.hasLiveVisibleBrowserWindow(in: NSApp.windows) {
            // Recover immediately if macOS delayed/dropped didChangeOcclusionStateNotification
            // when switching back from a fullscreen Space (#62).
            hasVisibleMainWindow = true
        }
        logBehavior("appDidBecomeActive", tabID: activeTab?.id, spaceID: activeSpaceID)
        recordDiagnosticBreadcrumb("activation.appearance")
        refreshSystemDarkMode()
        recordDiagnosticBreadcrumb("activation.visibility")
        // While the last-window-close stop is in effect there is no window to show
        // the visible tab in, so activation alone must not resume it (`isBrowserForegroundVisible`
        // remains false while `stoppedTabsForWindowClose` is true).
        reconcileForegroundVisibility(reason: "appBecomeActive")
        recordDiagnosticBreadcrumb("activation.window")
        for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
            if window.ignoresMouseEvents {
                window.ignoresMouseEvents = false
            }
        }
        if NSApp.keyWindow == nil,
           let main = NSApp.windows.first(where: {
               !( $0 is NSPanel)
                   && $0.frameAutosaveName != "ArchSettingsWindow"
                   && $0.isVisible
                   && !$0.isMiniaturized
                   && $0.attachedSheet == nil
           }) {
            main.makeKey()
        }
        scheduleActivationVisibilityRecoveryIfNeeded()
        recordDiagnosticBreadcrumb("activation.completed")
    }

    /// When switching back to a fullscreen Space, macOS often posts `appDidBecomeActive`
    /// while the Space slide animation is still in progress and `occlusionState` is still
    /// hidden. Re-check across the slide window so `hasVisibleMainWindow` never stays stuck
    /// `false` leaving the active tab deep-suspended (#97).
    internal func scheduleActivationVisibilityRecoveryIfNeeded() {
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        guard isAppActive, !hasVisibleMainWindow, !stoppedTabsForWindowClose else { return }

        activationVisibilityRecoveryTask = Task { @MainActor [weak self] in
            let checkpointsMs = [180, 500, 1000]
            var elapsed = 0
            for targetMs in checkpointsMs {
                let delta = max(0, targetMs - elapsed)
                elapsed = targetMs
                try? await Task.sleep(for: .milliseconds(delta))
                guard !Task.isCancelled, let self else { return }
                guard self.isAppActive, !self.hasVisibleMainWindow, !self.stoppedTabsForWindowClose else {
                    self.activationVisibilityRecoveryTask = nil
                    return
                }
                let allowKeyFallback = (targetMs >= 500 && NSApp.isActive)
                if Self.hasLiveVisibleBrowserWindow(in: NSApp.windows, allowActiveKeyFallback: allowKeyFallback) {
                    self.hasVisibleMainWindow = true
                    self.activationVisibilityRecoveryTask = nil
                    self.logBehavior(
                        "windowVisible",
                        tabID: self.activeTab?.id,
                        spaceID: self.activeSpaceID,
                        detail: "recoveredAfterActivation+\(targetMs)ms"
                    )
                    self.reconcileForegroundVisibility(reason: "activationVisibilityRecovery")
                    return
                }
            }
            self?.activationVisibilityRecoveryTask = nil
        }
    }

    /// A main window appeared. When the previous window state was "last window closed,
    /// all tabs stopped", the visible tab resumes through the same path as app
    /// activation. App activation alone cannot cover this: closing every window
    /// leaves Arch the active app, so reopening a window fires no become-active.
    public func handleMainWindowAppeared() {
        openMainWindowCount += 1
        hasVisibleMainWindow = true
        if stoppedTabsForWindowClose {
            stoppedTabsForWindowClose = false
            lastForegroundVisible = false
            reconcileForegroundVisibility(reason: "windowAppeared")
        }
        syncIdleSleepMonitorState()
        syncHangWatchdogState()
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
        activationVisibilityRecoveryTask?.cancel()
        activationVisibilityRecoveryTask = nil
        cancelFavoritePrewarm()
        cancelHoverPrewarm()
        endBackgroundVideo()
        stoppedTabsForWindowClose = true
        lastForegroundVisible = false
        stopIdleSleepMonitor()
        syncHangWatchdogState()
        for (tabID, managed) in managedTabs {
            managed.setMediaPlaybackSuspended(true)
            managed.setBackgroundPowerState(true, settings: effectiveExperimentalSettings, isAudible: false)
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

    /// Location of a tab inside either `sharedFavorites` or a specific Space's `tabs`.
    internal enum TabLocation: Equatable {
        case favorite(Int)
        case space(spaceIndex: Int, tabIndex: Int)
    }

    internal func locateTab(_ tabID: UUID) -> TabLocation? {
        if let fIdx = sharedFavorites.firstIndex(where: { $0.id == tabID }) {
            return .favorite(fIdx)
        }
        for sIdx in spaces.indices {
            if let tIdx = spaces[sIdx].tabs.firstIndex(where: { $0.id == tabID }) {
                return .space(spaceIndex: sIdx, tabIndex: tIdx)
            }
        }
        return nil
    }

    /// Mutates the tab identified by `tabID` regardless of whether it lives in `sharedFavorites`
    /// or inside a Space's `tabs`, returning the owning space ID (or `activeSpaceID` for shared favorites).
    @discardableResult
    internal func mutateTab<Result>(
        _ tabID: UUID,
        _ body: (inout BrowserTab, UUID) -> Result
    ) -> Result? {
        guard let location = locateTab(tabID) else { return nil }
        switch location {
        case .favorite(let fIdx):
            return body(&sharedFavorites[fIdx], activeSpaceID)
        case .space(let sIdx, let tIdx):
            let spaceID = spaces[sIdx].id
            return body(&spaces[sIdx].tabs[tIdx], spaceID)
        }
    }

    /// Looks up a tab across the shared Favorites grid and all Spaces.
    public func tab(withID tabID: UUID) -> BrowserTab? {
        guard let location = locateTab(tabID) else { return nil }
        switch location {
        case .favorite(let fIdx):
            return sharedFavorites[fIdx]
        case .space(let sIdx, let tIdx):
            return spaces[sIdx].tabs[tIdx]
        }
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
        if let heldID = heldDisplayTabID, heldID != tab.id, heldID != backgroundVideoID,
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
                      tab.id != displayedID, tab.id != backgroundVideoID,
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

    /// Called when WebKit commits a navigation response. Pulses the tab for user-visible
    /// transitions, including background favorite prewarms (#184), and reveals Display Hold after a short grace.
    internal func handleTabDidCommitNavigation(tabID: UUID) {
        dismissWebAuthnPrompt(forTab: tabID)
        triggerTabPulse(tabID, coalesceInterval: .milliseconds(300))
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

}
