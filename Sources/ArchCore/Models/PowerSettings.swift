import Foundation

public struct PowerSettings: Codable, Equatable, Sendable {
    /// Automatically unload WKWebViews of background tabs that have been idle past `idleSleepMinutes`.
    public var autoSleepIdleTabs: Bool
    /// Minutes of inactivity before a background tab's WebView is put to sleep (default 20 min).
    public var idleSleepMinutes: Int
    /// Suspend HTML5 media playback when switching away from a tab (off by default so background music keeps playing).
    public var pauseMediaInBackgroundTabs: Bool
    /// Immediately sleep background tabs belonging to hidden Spaces when switching Spaces.
    public var sleepHiddenSpacesOnSwitch: Bool
    /// Quit Arch automatically when the Mac goes to sleep, so no WebContent stays resident across sleep / DarkWake cycles.
    /// State is saved through the normal termination path and tabs restore on next launch.
    /// Opt-in: to the user an automatic quit looks like a crash.
    public var quitOnSystemSleep: Bool
    /// Record the whole-browser behavior log ("strong history": navigations, tab/space
    /// lifecycle, audio and power decisions, app milestones) as local append-only JSONL,
    /// so what each tab did can be reconstructed by time afterwards. Local only, never sent.
    public var behaviorLogEnabled: Bool
    /// Prewarm unloaded Favorite grid tabs a few at a time in the background after launch/space switch
    /// so clicking a favorite tile opens immediately like Arc. Skipped in macOS Low Power Mode.
    public var prewarmFavoriteTabs: Bool
    /// Warm-and-Freeze (#162): 暖気・ハイドレーション完了直後に未選択タイルを WebKit `_suspendPage:` で
    /// 完全凍結し、CPU 起床ゼロの超省電力状態のまま即座に復帰できるようにする。
    public var freezePrewarmedFavorites: Bool
    /// ホバー予測プリウォーム (#162): 未読み込みのタイルにカーソルを一定時間乗せた瞬間に先読みを開始する。
    public var hoverPrewarmFavorites: Bool
    /// Keep loaded Favorite grid tabs exempt from automatic idle sleep (manual sleep & Cmd+W still work).
    public var excludeFavoritesFromIdleSleep: Bool
    /// Automatically step up non-intrusive power saving (animation freeze, tile retention reduction,
    /// narrower prewarm & hidden-view caps) on battery power, Low Power Mode, or thermal pressure,
    /// while preserving full responsiveness on AC power.
    public var adaptiveBatteryPowerSaving: Bool

    /// フロー（Today）のタブを、最後に見てから何時間でアーカイブするか。0 はしない。
    public var flowArchiveHours: Int
    /// 放置時間を数え始める時刻。有効にした時点より前は数えない。
    public var flowArchiveSince: Date

    public static let flowArchiveHourOptions: [Int] = [0, 12, 24, 72, 168, 720]
    public static let idleMinuteOptions: [Int] = [5, 10, 15, 20, 30, 60]

    public init(
        autoSleepIdleTabs: Bool = true,
        idleSleepMinutes: Int = 20,
        pauseMediaInBackgroundTabs: Bool = false,
        sleepHiddenSpacesOnSwitch: Bool = false,
        quitOnSystemSleep: Bool = false,
        behaviorLogEnabled: Bool = true,
        prewarmFavoriteTabs: Bool = true,
        freezePrewarmedFavorites: Bool = true,
        hoverPrewarmFavorites: Bool = true,
        excludeFavoritesFromIdleSleep: Bool = true,
        adaptiveBatteryPowerSaving: Bool = true,
        flowArchiveHours: Int = 24,
        flowArchiveSince: Date = Date(timeIntervalSinceReferenceDate: 0)
    ) {
        self.autoSleepIdleTabs = autoSleepIdleTabs
        self.idleSleepMinutes = idleSleepMinutes
        self.pauseMediaInBackgroundTabs = pauseMediaInBackgroundTabs
        self.sleepHiddenSpacesOnSwitch = sleepHiddenSpacesOnSwitch
        self.quitOnSystemSleep = quitOnSystemSleep
        self.behaviorLogEnabled = behaviorLogEnabled
        self.prewarmFavoriteTabs = prewarmFavoriteTabs
        self.freezePrewarmedFavorites = freezePrewarmedFavorites
        self.hoverPrewarmFavorites = hoverPrewarmFavorites
        self.excludeFavoritesFromIdleSleep = excludeFavoritesFromIdleSleep
        self.adaptiveBatteryPowerSaving = adaptiveBatteryPowerSaving
        self.flowArchiveHours = flowArchiveHours
        self.flowArchiveSince = flowArchiveSince
    }

    private enum CodingKeys: String, CodingKey {
        case autoSleepIdleTabs, idleSleepMinutes, pauseMediaInBackgroundTabs, sleepHiddenSpacesOnSwitch, behaviorLogEnabled, prewarmFavoriteTabs, freezePrewarmedFavorites, hoverPrewarmFavorites, excludeFavoritesFromIdleSleep, adaptiveBatteryPowerSaving
        case flowArchiveHours, flowArchiveSince
        // 旧キー `quitOnSystemSleep` は既定オンのまま全利用者の state.json に保存されているため読まない。
        case quitOnSystemSleep = "quitOnSystemSleepOptIn"
    }

    /// Custom decoder so state.json files written before a field existed still load,
    /// with each missing field falling back to its default instead of failing the whole decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoSleepIdleTabs = try c.decodeIfPresent(Bool.self, forKey: .autoSleepIdleTabs) ?? true
        idleSleepMinutes = try c.decodeIfPresent(Int.self, forKey: .idleSleepMinutes) ?? 20
        pauseMediaInBackgroundTabs = try c.decodeIfPresent(Bool.self, forKey: .pauseMediaInBackgroundTabs) ?? false
        sleepHiddenSpacesOnSwitch = try c.decodeIfPresent(Bool.self, forKey: .sleepHiddenSpacesOnSwitch) ?? false
        quitOnSystemSleep = try c.decodeIfPresent(Bool.self, forKey: .quitOnSystemSleep) ?? false
        behaviorLogEnabled = try c.decodeIfPresent(Bool.self, forKey: .behaviorLogEnabled) ?? true
        prewarmFavoriteTabs = try c.decodeIfPresent(Bool.self, forKey: .prewarmFavoriteTabs) ?? true
        freezePrewarmedFavorites = try c.decodeIfPresent(Bool.self, forKey: .freezePrewarmedFavorites) ?? true
        hoverPrewarmFavorites = try c.decodeIfPresent(Bool.self, forKey: .hoverPrewarmFavorites) ?? true
        excludeFavoritesFromIdleSleep = try c.decodeIfPresent(Bool.self, forKey: .excludeFavoritesFromIdleSleep) ?? true
        adaptiveBatteryPowerSaving = try c.decodeIfPresent(Bool.self, forKey: .adaptiveBatteryPowerSaving) ?? true
        flowArchiveHours = try c.decodeIfPresent(Int.self, forKey: .flowArchiveHours) ?? 24
        flowArchiveSince = try c.decodeIfPresent(Date.self, forKey: .flowArchiveSince) ?? Date()
    }
}
