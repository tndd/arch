import SwiftUI

/// Logical grouping of settings categories in the vertical sidebar.
public enum SettingsCategoryGroup: String, CaseIterable, Identifiable, Sendable {
    case general
    case siteAndExtensions
    case advanced

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "一般"
        case .siteAndExtensions: return "サイトと拡張機能"
        case .advanced: return "詳細"
        }
    }
}

/// Ordered categories displayed in the vertical settings sidebar.
/// Order: app-specific settings -> same order as URL-bar Site Control Center (Passwords, Ad Blocker, Dark Mode) -> Experimental last.
public enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case translation
    case power
    case passwords
    case adBlock
    case darkMode
    case experimental

    public var id: String { rawValue }

    public var group: SettingsCategoryGroup {
        switch self {
        case .appearance, .translation, .power:
            return .general
        case .passwords, .adBlock, .darkMode:
            return .siteAndExtensions
        case .experimental:
            return .advanced
        }
    }

    public var title: String {
        switch self {
        case .appearance: return "外観"
        case .translation: return "翻訳"
        case .power: return "省電力"
        case .passwords: return "パスワード"
        case .adBlock: return "広告ブロック"
        case .darkMode: return "ダークモード"
        case .experimental: return "実験的機能"
        }
    }

    public var subtitle: String {
        switch self {
        case .appearance: return "フォント・UI スケール・レイアウト"
        case .translation: return "オンデバイス翻訳の動作とサイト別ルール"
        case .power: return "バックグラウンドタブの休止・バッテリー管理"
        case .passwords: return "Bitwarden 連携・パスキー・Touch ID"
        case .adBlock: return "広告・トラッカー遮断とカスタムフィルタ"
        case .darkMode: return "強制ダークモードと色調・カスタム CSS"
        case .experimental: return "WebKit SPI・開発者ツール・プロセス診断"
        }
    }

    public var iconName: String {
        switch self {
        case .appearance: return "paintbrush.fill"
        case .translation: return "translate"
        case .power: return "leaf.fill"
        case .passwords: return "key.fill"
        case .adBlock: return "shield.lefthalf.filled"
        case .darkMode: return "moon.fill"
        case .experimental: return "cpu"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .appearance: return .blue
        case .translation: return .indigo
        case .power: return .green
        case .passwords: return .orange
        case .adBlock: return .teal
        case .darkMode: return .purple
        case .experimental: return .gray
        }
    }

    public static func categories(in group: SettingsCategoryGroup) -> [SettingsCategory] {
        allCases.filter { $0.group == group }
    }
}

public struct SettingsView: View {
    @Bindable public var store: BrowserStore
    @State private var selectedCategory: SettingsCategory = .appearance
    @State private var hoveredCategory: SettingsCategory?
    @State private var installedFonts: (curated: [String], others: [String]) = AppearanceSettings.installedFontFamilies()

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 0) {
            verticalSidebar

            Divider()

            detailPane
        }
        .frame(minWidth: 680, idealWidth: 780, maxWidth: .infinity, minHeight: 480, idealHeight: 620, maxHeight: .infinity)
        .background(SettingsWindowResizabilityConfigurator())
    }

    // MARK: - Left Vertical Category Sidebar

    private var verticalSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Arch 設定")
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(SettingsCategoryGroup.allCases) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 2)

                            ForEach(SettingsCategory.categories(in: group)) { category in
                                sidebarRow(for: category)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
        .frame(width: 216)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func sidebarRow(for category: SettingsCategory) -> some View {
        let isSelected = selectedCategory == category
        let isHovered = hoveredCategory == category

        return Button {
            selectedCategory = category
        } label: {
            HStack(spacing: 10) {
                Image(systemName: category.iconName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        category.badgeColor.gradient,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )

                Text(category.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredCategory = hovering ? category : (hoveredCategory == category ? nil : hoveredCategory)
        }
    }

    // MARK: - Right Detail Pane

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: selectedCategory.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(
                        selectedCategory.badgeColor.gradient,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedCategory.title)
                        .font(.system(size: 17, weight: .semibold))
                    Text(selectedCategory.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch selectedCategory {
                case .appearance:
                    appearanceTab
                case .translation:
                    translationTab
                case .power:
                    powerTab
                case .passwords:
                    BitwardenSettingsTabView(store: store)
                case .adBlock:
                    embeddedExtensionCard {
                        AdBlockPopoverView(store: store, embeddedInSettings: true)
                    }
                case .darkMode:
                    embeddedExtensionCard {
                        DarkModePopoverView(store: store, embeddedInSettings: true)
                    }
                case .experimental:
                    ExperimentalSettingsTabView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func embeddedExtensionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content()
                    .padding(18)
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
            }
            .padding(20)
        }
    }

    // MARK: - Appearance Pane

    private var appearanceTab: some View {
        Form {
            Section("ブラウザ UI フォント") {
                Picker("UI フォントファミリー", selection: Binding(
                    get: { store.appearanceSettings.uiFontFamily },
                    set: { family in store.updateAppearance { $0.uiFontFamily = family } }
                )) {
                    Text("システム標準 (SF Pro)").tag(AppearanceSettings.systemFontIdentifier)
                    Text("システム丸文字 (SF Rounded)").tag(AppearanceSettings.roundedSystemFontIdentifier)
                    if !installedFonts.curated.isEmpty {
                        Divider()
                        ForEach(installedFonts.curated, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    if !installedFonts.others.isEmpty {
                        Divider()
                        ForEach(installedFonts.others, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }

                Picker("UI フォントの太さ", selection: Binding(
                    get: { store.appearanceSettings.uiFontWeight },
                    set: { weight in store.updateAppearance { $0.uiFontWeight = weight } }
                )) {
                    ForEach(UIFontWeightPreference.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text("プレビュー")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Arch Browser — タブ・フォルダ表示")
                        .font(store.appearanceSettings.uiFont(size: CGFloat(store.appearanceSettings.sidebarFontSize), role: .emphasis))
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("サイドバーのフォントサイズ")
                        Spacer()
                        Text("\(String(format: "%.1f", store.appearanceSettings.sidebarFontSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.sidebarFontSize },
                            set: { val in store.updateAppearance { $0.sidebarFontSize = val } }
                        ),
                        in: 11.0...20.0,
                        step: 0.5
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("UI スケール")
                        Spacer()
                        Text("\(Int((store.appearanceSettings.uiScale * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.uiScale },
                            set: { val in store.updateAppearance { $0.uiScale = val } }
                        ),
                        in: 0.75...1.30,
                        step: 0.05
                    )
                }
            }

            Section("Web ページのタイポグラフィ") {
                LabeledContent("フォント描画方式") {
                    Text(WebFontRenderingMode.system.displayName)
                        .foregroundStyle(.secondary)
                }

                Picker("Web フォント上書き", selection: Binding(
                    get: { store.appearanceSettings.webFontFamily },
                    set: { family in store.updateAppearance { $0.webFontFamily = family } }
                )) {
                    Text("サイトの既定フォント").tag("")
                    Text("システム標準 (SF Pro)").tag(AppearanceSettings.webSystemFontIdentifier)
                    Text("システム丸文字 (SF Rounded)").tag(AppearanceSettings.roundedSystemFontIdentifier)
                    if !installedFonts.curated.isEmpty {
                        Divider()
                        ForEach(installedFonts.curated, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    if !installedFonts.others.isEmpty {
                        Divider()
                        ForEach(installedFonts.others, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("既定のページ拡大率")
                        Spacer()
                        Text("\(Int((store.appearanceSettings.defaultPageZoom * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.defaultPageZoom },
                            set: { val in store.updateAppearance { $0.defaultPageZoom = val } }
                        ),
                        in: 0.50...2.00,
                        step: 0.05
                    )
                }
            }

            Section("レイアウト") {
                Picker("お気に入りの列数", selection: Binding(
                    get: { store.appearanceSettings.favoriteColumns },
                    set: { cols in store.updateAppearance { $0.favoriteColumns = cols } }
                )) {
                    Text("2 列").tag(2)
                    Text("3 列").tag(3)
                    Text("4 列").tag(4)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("ウィンドウ外枠（ベゼル）の太さ")
                        Spacer()
                        Text("\(Int(store.appearanceSettings.bezelThickness.rounded())) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.bezelThickness },
                            set: { val in store.updateAppearance { $0.bezelThickness = val } }
                        ),
                        in: 3.0...10.0,
                        step: 1.0
                    )
                }

                Toggle("オーバーレイスクロールバーを使用", isOn: Binding(
                    get: { store.appearanceSettings.useOverlayScrollbars },
                    set: { enabled in store.updateAppearance { $0.useOverlayScrollbars = enabled } }
                ))
            }

            Section {
                HStack {
                    Spacer()
                    Button("外観設定を初期値に戻す") {
                        store.resetAppearanceToDefaults()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Translation Pane

    private var translationTab: some View {
        Form {
            Section("オンデバイス翻訳") {
                Picker("既定の翻訳先言語", selection: Binding(
                    get: { store.translationSettings.targetLanguage },
                    set: { code in store.updateTranslationSettings { $0.targetLanguage = code } }
                )) {
                    ForEach(TranslationLanguageOption.supportedTargets) { lang in
                        Text(lang.displayName).tag(lang.code)
                    }
                }

                Picker("外国語ページを開いたときの動作", selection: Binding(
                    get: { store.translationSettings.behavior },
                    set: { mode in store.updateTranslationSettings { $0.behavior = mode } }
                )) {
                    ForEach(TranslationBehavior.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Text(store.translationSettings.behavior.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("常に自動翻訳するサイト") {
                let domains = Array(store.translationSettings.alwaysTranslateDomains).sorted()
                if domains.isEmpty {
                    Text("登録されているサイトはありません。各サイトの翻訳ポップオーバー内の歯車アイコンから追加できます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(domains, id: \.self) { domain in
                        HStack {
                            Text(domain)
                            Spacer()
                            Button("削除") {
                                store.setSiteTranslationRule(.inheritDefault, forHost: domain)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }

            Section("翻訳しないサイト") {
                let domains = Array(store.translationSettings.neverTranslateDomains).sorted()
                if domains.isEmpty {
                    Text("除外サイトはありません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(domains, id: \.self) { domain in
                        HStack {
                            Text(domain)
                            Spacer()
                            Button("削除") {
                                store.setSiteTranslationRule(.inheritDefault, forHost: domain)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Power Pane

    private var powerTab: some View {
        Form {
            Section("バッテリーとバックグラウンドタブ") {
                Toggle("操作していないバックグラウンドタブを自動休止", isOn: Binding(
                    get: { store.powerSettings.autoSleepIdleTabs },
                    set: { enabled in store.updatePowerSettings { $0.autoSleepIdleTabs = enabled } }
                ))

                if store.powerSettings.autoSleepIdleTabs {
                    Picker("休止までの待機時間", selection: Binding(
                        get: { store.powerSettings.idleSleepMinutes },
                        set: { mins in store.updatePowerSettings { $0.idleSleepMinutes = mins } }
                    )) {
                        ForEach(PowerSettings.idleMinuteOptions, id: \.self) { mins in
                            Text("\(mins) 分").tag(mins)
                        }
                    }
                }

                Toggle("バックグラウンドタブのメディア再生を一時停止", isOn: Binding(
                    get: { store.powerSettings.pauseMediaInBackgroundTabs },
                    set: { enabled in store.updatePowerSettings { $0.pauseMediaInBackgroundTabs = enabled } }
                ))

                Toggle("スペース切替時に非表示スペースのタブを解放", isOn: Binding(
                    get: { store.powerSettings.sleepHiddenSpacesOnSwitch },
                    set: { enabled in store.updatePowerSettings { $0.sleepHiddenSpacesOnSwitch = enabled } }
                ))

                Toggle("Mac のスリープ時に Arch を自動終了", isOn: Binding(
                    get: { store.powerSettings.quitOnSystemSleep },
                    set: { enabled in store.updatePowerSettings { $0.quitOnSystemSleep = enabled } }
                ))

                Text("音声を再生中のタブは休止・一時停止の対象外となるため、バックグラウンドの YouTube や音楽再生は途切れません。Mac スリープ時の自動終了を有効にすると、次回起動時にタブが復元されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("行動ログ（診断用）") {
                Toggle("行動ログを記録する（強履歴）", isOn: Binding(
                    get: { store.powerSettings.behaviorLogEnabled },
                    set: { enabled in store.updatePowerSettings { $0.behaviorLogEnabled = enabled } }
                ))

                Text("ページ遷移、タブ／スペースの状態変化、音声・省電力判定、アプリ終了をローカルの追記ログ（14日間保持）として記録します。バッテリー消費データと時刻で突合するために使用され、外部には一切送信されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("現在のメモリ使用状況") {
                LabeledContent("メモリに読み込み済みの WebView") {
                    Text("\(store.loadedTabIDs.count) 件")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("休止可能なバックグラウンドタブ") {
                    Text("\(store.backgroundLoadedTabCount) 件")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("バックグラウンドタブを今すぐ休止") {
                        store.sleepAllBackgroundTabs()
                    }
                    .disabled(store.backgroundLoadedTabCount == 0)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Experimental & Developer Pane

private struct ExperimentalSettingsTabView: View {
    @Bindable var store: BrowserStore
    @State private var probeEntries: [SPIProbeEntry] = []
    @State private var activeDiag: WebKitTabDiagnostics?
    @State private var isProbeExpanded: Bool = false

    private var spiEffective: Bool {
        store.experimentalSettings.masterSPIEnabled && !store.isSPISafeModeActive
    }

    var body: some View {
        Form {
            Section("開発者ツール") {
                Toggle("Web インスペクタを有効化（Safari 開発メニュー）", isOn: Binding(
                    get: { store.experimentalSettings.enableWebInspector },
                    set: { val in store.updateExperimentalSettings { $0.enableWebInspector = val } }
                ))

                Text("オンにすると macOS Safari の「開発」メニューから Arch 内の各タブの DOM・コンソール・ネットワークを検査できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("安全性とクラッシュループ保護") {
                if store.isSPISafeModeActive {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("セーフモード作動中 — Private SPI は無効化されています")
                                .font(.headline)
                            if let reason = store.spiSafeModeReason {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("セーフモードを解除して SPI を再有効化") {
                                store.resetSPISafeMode()
                                refreshDiagnostics()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                    }
                } else {
                    Label("監視ステータス正常（起動時に Option キー長押し、または --safe-mode でセーフモード起動）", systemImage: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("分離された WebKit Private SPI を有効化", isOn: Binding(
                    get: { store.experimentalSettings.masterSPIEnabled },
                    set: { val in
                        store.updateExperimentalSettings { $0.masterSPIEnabled = val }
                        refreshDiagnostics()
                    }
                ))
                .disabled(store.isSPISafeModeActive)
            }

            Section("省電力・描画 WebKit SPI") {
                Picker("非アクティブタブのスケジューリング方針", selection: Binding(
                    get: { store.experimentalSettings.inactiveSchedulingPolicy },
                    set: { val in store.updateExperimentalSettings { $0.inactiveSchedulingPolicy = val } }
                )) {
                    ForEach(InactiveSchedulingPolicyOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }

                Toggle("非表示ページの DOM タイマー段階的スロットリング", isOn: Binding(
                    get: { store.experimentalSettings.enableEscalatingTimerThrottling },
                    set: { val in store.updateExperimentalSettings { $0.enableEscalatingTimerThrottling = val } }
                ))
                .disabled(!spiEffective)

                Toggle("RunningBoard NearSuspended アサーション", isOn: Binding(
                    get: { store.experimentalSettings.enableNearSuspendedAssertions },
                    set: { val in store.updateExperimentalSettings { $0.enableNearSuspendedAssertions = val } }
                ))
                .disabled(!spiEffective)

                Toggle("WebGL で省電力 GPU を優先", isOn: Binding(
                    get: { store.experimentalSettings.enableLowPowerWebGL },
                    set: { val in store.updateExperimentalSettings { $0.enableLowPowerWebGL = val } }
                ))
                .disabled(!spiEffective)

                Toggle("オフスクリーンタイルの積極的な保持を無効化", isOn: Binding(
                    get: { store.experimentalSettings.disableAggressiveTileRetention },
                    set: { val in store.updateExperimentalSettings { $0.disableAggressiveTileRetention = val } }
                ))
                .disabled(!spiEffective)

                Toggle("バックグラウンドタブの CSS / Web アニメーションを凍結", isOn: Binding(
                    get: { store.experimentalSettings.enableBackgroundAnimationFreeze },
                    set: { val in store.updateExperimentalSettings { $0.enableBackgroundAnimationFreeze = val } }
                ))
                .disabled(!spiEffective)

                Toggle("タブ切替時にページを深くサスペンド（_suspendPage:）", isOn: Binding(
                    get: { store.experimentalSettings.enableDeepPageSuspend },
                    set: { val in store.updateExperimentalSettings { $0.enableDeepPageSuspend = val } }
                ))
                .disabled(!spiEffective)

                Toggle("ページ描画更新を 60fps 付近に制限（オフで 120Hz ProMotion）", isOn: Binding(
                    get: { store.experimentalSettings.prefer60FPS },
                    set: { val in store.updateExperimentalSettings { $0.prefer60FPS = val } }
                ))
                .disabled(!spiEffective)
            }

            Section("ライブ WebKit デバッグ HUD") {
                Toggle("リソース使用量オーバーレイ（CPU / RAM / FPS）", isOn: Binding(
                    get: { store.experimentalSettings.showResourceUsageOverlay },
                    set: { val in store.updateExperimentalSettings { $0.showResourceUsageOverlay = val } }
                ))
                .disabled(!spiEffective)

                Toggle("コンポジット境界線と再描画カウンター", isOn: Binding(
                    get: { store.experimentalSettings.showCompositingBorders },
                    set: { val in store.updateExperimentalSettings { $0.showCompositingBorders = val } }
                ))
                .disabled(!spiEffective)

                HStack {
                    Button("バックグラウンドページを今すぐ凍結") {
                        Task {
                            _ = await store.suspendAllBackgroundTabsSPI()
                            refreshDiagnostics()
                        }
                    }
                    .disabled(!spiEffective || store.backgroundLoadedTabCount == 0)

                    Spacer()

                    Button("診断情報を更新") {
                        refreshDiagnostics()
                    }
                }
            }

            Section("アクティブタブのプロセス診断") {
                if let diag = activeDiag {
                    LabeledContent("WebContent PID", value: diag.webProcessPID > 0 ? "\(diag.webProcessPID)" : "なし")
                    LabeledContent("GPU プロセス PID", value: diag.gpuProcessPID > 0 ? "\(diag.gpuProcessPID)" : "なし")
                    LabeledContent("プロセス状態", value: diag.processStateLabel)
                    LabeledContent("サスペンド / 音声 / スリープ抑止", value: "\(diag.isSuspended ? "はい" : "いいえ") / \(diag.isPlayingAudio ? "再生中" : "無音") / \(diag.hasSleepDisabler ? "有効" : "なし")")
                    LabeledContent("レイヤーツリー更新回数", value: "\(diag.layerUpdateCount)")
                } else {
                    Text("読み込み済みのアクティブな WebView がありません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                let availableCount = probeEntries.filter(\.isAvailable).count
                DisclosureGroup("ランタイム SPI プローブ（\(availableCount)/\(probeEntries.count) 利用可能）", isExpanded: $isProbeExpanded) {
                    ForEach(probeEntries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: entry.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.isAvailable ? .green : .red)
                                .font(.system(size: 11))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(entry.targetClass).\(entry.symbol)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(entry.note) — [\(entry.typeEncoding)]")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshDiagnostics()
        }
    }

    private func refreshDiagnostics() {
        probeEntries = WebKitSPI.probeAllCapabilities()
        activeDiag = store.activeTabDiagnostics()
    }
}

/// Ensures the macOS SwiftUI `Settings` scene window always allows resizing.
private struct SettingsWindowResizabilityConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            Self.applyResizability(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            Self.applyResizability(to: nsView.window)
        }
    }

    private static func applyResizability(to window: NSWindow?) {
        guard let window else { return }
        if !window.styleMask.contains(.resizable) {
            window.styleMask.insert(.resizable)
        }
        window.contentMinSize = NSSize(width: 680, height: 480)
    }
}
