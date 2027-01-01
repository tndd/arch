import Foundation

public struct PersistedBrowserState: Codable, Sendable {
    public var spaces: [Space]
    public var activeSpaceID: UUID?
    /// Cross-space shared Favorite grid tabs. `nil` when decoding legacy state.json files
    /// that stored favorites inside individual `Space.tabs`, triggering automatic migration.
    public var sharedFavorites: [BrowserTab]?
    /// Website data store identifier shared by all tabs in `sharedFavorites` so logins
    /// (Gmail, Gemini, Muse, YouTube, etc.) stay consistent across every Space.
    public var favoritesProfileID: UUID?
    /// Optional per-tab isolated session containers (#92).
    public var sessionProfiles: [TabSessionProfile]
    public var isSidebarVisible: Bool
    public var sidebarWidth: Double
    public var adBlockSettings: AdBlockSettings
    public var darkModeSettings: DarkModeSettings
    public var appearanceSettings: AppearanceSettings
    public var translationSettings: TranslationSettings
    public var powerSettings: PowerSettings
    public var experimentalSettings: ExperimentalEngineSettings
    public var bitwardenSettings: BitwardenSettings
    public var siteZoomLevels: [String: Double]
    /// 削除済みのスペースやセッションのうち、サイトデータをまだ消し終えていないもの。
    public var pendingWebsiteDataRemovals: [UUID]

    public init(
        spaces: [Space],
        activeSpaceID: UUID?,
        sharedFavorites: [BrowserTab]? = nil,
        favoritesProfileID: UUID? = nil,
        sessionProfiles: [TabSessionProfile] = [],
        isSidebarVisible: Bool,
        sidebarWidth: Double = 224,
        adBlockSettings: AdBlockSettings,
        darkModeSettings: DarkModeSettings,
        appearanceSettings: AppearanceSettings = AppearanceSettings(),
        translationSettings: TranslationSettings = TranslationSettings(),
        powerSettings: PowerSettings = PowerSettings(),
        experimentalSettings: ExperimentalEngineSettings = ExperimentalEngineSettings(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings(),
        siteZoomLevels: [String: Double] = [:],
        pendingWebsiteDataRemovals: [UUID] = []
    ) {
        self.spaces = spaces
        self.activeSpaceID = activeSpaceID
        self.sharedFavorites = sharedFavorites
        self.favoritesProfileID = favoritesProfileID
        self.sessionProfiles = sessionProfiles
        self.isSidebarVisible = isSidebarVisible
        self.sidebarWidth = sidebarWidth
        self.adBlockSettings = adBlockSettings
        self.darkModeSettings = darkModeSettings
        self.appearanceSettings = appearanceSettings
        self.translationSettings = translationSettings
        self.powerSettings = powerSettings
        self.experimentalSettings = experimentalSettings
        self.bitwardenSettings = bitwardenSettings
        self.siteZoomLevels = siteZoomLevels
        self.pendingWebsiteDataRemovals = pendingWebsiteDataRemovals
    }

    private enum CodingKeys: String, CodingKey {
        case spaces, activeSpaceID, sharedFavorites, favoritesProfileID, sessionProfiles, isSidebarVisible, sidebarWidth, adBlockSettings, darkModeSettings, appearanceSettings, translationSettings, powerSettings, experimentalSettings, bitwardenSettings, siteZoomLevels, pendingWebsiteDataRemovals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spaces = try c.decode([Space].self, forKey: .spaces)
        activeSpaceID = try c.decodeIfPresent(UUID.self, forKey: .activeSpaceID)
        sharedFavorites = try c.decodeIfPresent([BrowserTab].self, forKey: .sharedFavorites)
        favoritesProfileID = try c.decodeIfPresent(UUID.self, forKey: .favoritesProfileID)
        sessionProfiles = try c.decodeIfPresent([TabSessionProfile].self, forKey: .sessionProfiles) ?? []
        isSidebarVisible = try c.decodeIfPresent(Bool.self, forKey: .isSidebarVisible) ?? true
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? 224
        adBlockSettings = try c.decodeIfPresent(AdBlockSettings.self, forKey: .adBlockSettings) ?? AdBlockSettings()
        darkModeSettings = try c.decodeIfPresent(DarkModeSettings.self, forKey: .darkModeSettings) ?? DarkModeSettings()
        let decodedAppearance = try c.decodeIfPresent(AppearanceSettings.self, forKey: .appearanceSettings) ?? AppearanceSettings()
        appearanceSettings = decodedAppearance
        translationSettings = try c.decodeIfPresent(TranslationSettings.self, forKey: .translationSettings)
            ?? TranslationSettings(targetLanguage: decodedAppearance.legacyTranslationTargetLanguage ?? "ja")
        powerSettings = try c.decodeIfPresent(PowerSettings.self, forKey: .powerSettings) ?? PowerSettings()
        experimentalSettings = try c.decodeIfPresent(ExperimentalEngineSettings.self, forKey: .experimentalSettings) ?? ExperimentalEngineSettings()
        bitwardenSettings = try c.decodeIfPresent(BitwardenSettings.self, forKey: .bitwardenSettings) ?? BitwardenSettings()
        siteZoomLevels = try c.decodeIfPresent([String: Double].self, forKey: .siteZoomLevels) ?? [:]
        pendingWebsiteDataRemovals = try c.decodeIfPresent([UUID].self, forKey: .pendingWebsiteDataRemovals) ?? []
    }
}

extension BrowserStore {
    /// Dedicated serial background queue so JSON encoding & atomic fsync/rename writes
    /// for `state.json` and 2,000-entry `history.json` never stall `@MainActor` UI responsiveness.
    private static let persistenceQueue = DispatchQueue(
        label: "dev.arch.browser.persistence",
        qos: .utility
    )

    internal func makePersistedSnapshot() -> PersistedBrowserState {
        PersistedBrowserState(
            spaces: spaces,
            activeSpaceID: activeSpaceID,
            sharedFavorites: sharedFavorites,
            favoritesProfileID: favoritesProfileID,
            sessionProfiles: sessionProfiles,
            isSidebarVisible: isSidebarVisible,
            sidebarWidth: Double(sidebarWidth),
            adBlockSettings: adBlockSettings,
            darkModeSettings: darkModeSettings,
            appearanceSettings: appearanceSettings,
            translationSettings: translationSettings,
            powerSettings: powerSettings,
            experimentalSettings: experimentalSettings,
            bitwardenSettings: bitwardenSettings,
            siteZoomLevels: siteZoomLevels,
            pendingWebsiteDataRemovals: pendingWebsiteDataRemovals.sorted { $0.uuidString < $1.uuidString }
        )
    }

    internal func scheduleSave() {
        saveWorkItem?.cancel()
        let item = Self.makeStateSaveWorkItem(snapshot: makePersistedSnapshot(), url: stateFileURL)
        saveWorkItem = item
        Self.persistenceQueue.asyncAfter(deadline: .now() + stateSaveDebouncer.delay(), execute: item)
    }

    public func saveImmediately() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        historySaveWorkItem?.cancel()
        historySaveWorkItem = nil
        stateSaveDebouncer.reset()
        historySaveDebouncer.reset()

        let snapshot = makePersistedSnapshot()
        let historySnapshot = history
        let sURL = stateFileURL
        let hURL = historyFileURL

        Self.persistenceQueue.sync {
            Self.saveState(snapshot, to: sURL)
            Self.saveHistory(historySnapshot, to: hURL)
        }
        FaviconCache.shared.flushPersistence()
    }

    internal func scheduleHistorySave() {
        historySaveWorkItem?.cancel()
        let item = Self.makeHistorySaveWorkItem(entries: history, url: historyFileURL)
        historySaveWorkItem = item
        Self.persistenceQueue.asyncAfter(deadline: .now() + historySaveDebouncer.delay(), execute: item)
    }

    nonisolated private static func makeStateSaveWorkItem(
        snapshot: PersistedBrowserState,
        url: URL
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            saveState(snapshot, to: url)
        }
    }

    nonisolated private static func makeHistorySaveWorkItem(
        entries: [HistoryEntry],
        url: URL
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            saveHistory(entries, to: url)
        }
    }

    /// 読めない履歴は退避してから空で始める。次の保存で元のファイルを失わないため。
    internal static func loadHistory(from url: URL) -> (entries: [HistoryEntry], backup: URL?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], nil) }
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return ([], backupUnusableFile(at: url))
        }
        return (entries, nil)
    }

    nonisolated private static func saveHistory(_ entries: [HistoryEntry], to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    internal static func defaultStateFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Arch", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    internal static func loadState(from url: URL) -> PersistedBrowserState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedBrowserState.self, from: data)
    }

    /// Outcome of trying to load the state file at launch, distinguishing a genuine
    /// first launch (no file yet) from a file that exists but cannot be used.
    /// Before Issue #38 both collapsed into the same `nil`, so a decode failure was
    /// treated as a first launch and the seeded defaults overwrote the user's file.
    internal enum StateFileLoad {
        case loaded(PersistedBrowserState)
        case missing
        case unusable
    }

    internal static func loadStateFile(from url: URL) -> StateFileLoad {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let state = loadState(from: url), !state.spaces.isEmpty else { return .unusable }
        return .loaded(state)
    }

    /// Copies an unusable file aside as `<name>.backup-<timestamp>.json` next to
    /// the original, so seeding the defaults never destroys the only copy of the
    /// user's spaces and tabs. Returns the backup URL, or nil when there was
    /// nothing to copy or the copy failed.
    internal static func backupUnusableFile(at url: URL, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let dir = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(name).backup-\(stamp).json")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(name).backup-\(stamp)-\(suffix).json")
            suffix += 1
        }
        do {
            try fm.copyItem(at: url, to: candidate)
            return candidate
        } catch {
            return nil
        }
    }

    nonisolated private static func saveState(_ state: PersistedBrowserState, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }

    internal static func makeDefaultSharedFavorites() -> [BrowserTab] {
        [
            BrowserTab(title: "YouTube", urlString: "https://www.youtube.com", isFavorite: true),
            BrowserTab(title: "GitHub", urlString: "https://github.com", isFavorite: true)
        ]
    }

    internal static func makeDefaultSpaces() -> [Space] {
        let mainFolder = TabFolder(name: "Main", isExpanded: false)
        let personalTabs = [
            BrowserTab(title: "Wikipedia", urlString: "https://www.wikipedia.org", isPinned: true),
            BrowserTab(title: "Apple Developer", urlString: "https://developer.apple.com", isPinned: true, folderID: mainFolder.id),
            BrowserTab(title: "Google", urlString: "https://www.google.com")
        ]
        let personal = Space(
            name: "Space 1",
            themeColor: .gray,
            folders: [mainFolder],
            tabs: personalTabs
        )

        let workTabs = [
            BrowserTab(title: "Apple Developer", urlString: "https://developer.apple.com/documentation/webkit", isPinned: true),
            BrowserTab(title: "Swift.org", urlString: "https://www.swift.org")
        ]
        let work = Space(
            name: "Work",
            themeColor: .blue,
            folders: [],
            tabs: workTabs
        )
        return [personal, work]
    }
}
