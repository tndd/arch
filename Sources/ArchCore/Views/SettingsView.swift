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
/// Order: app-specific settings -> same order as URL-bar Site Control Center (Dark Mode, Ad Blocker, Passwords) -> Experimental last.
public enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case translation
    case power
    case darkMode
    case adBlock
    case passwords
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
        case .darkMode: return "ページの配色"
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
        case .darkMode: return "ダーク / ライト配色と色調・カスタム CSS"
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
        case .darkMode: return "circle.lefthalf.filled"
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

            Divider()
                .opacity(0.4)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Arch v\(UpdateCheckService.currentAppVersion)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.checkForUpdates(userInitiated: true)
                    } label: {
                        if store.isCheckingForUpdates {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text("更新を確認")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.isCheckingForUpdates)
                }

                if case .updateAvailable(let release) = store.updateCheckResult {
                    Button("v\(release.version) をダウンロード…") {
                        store.openTab(url: release.dmgDownloadURL ?? release.htmlURL, activate: true)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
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
                    AdjustmentButtons(
                        value: Binding(
                            get: { store.appearanceSettings.sidebarFontSize },
                            set: { val in store.updateAppearance { $0.sidebarFontSize = val } }
                        ),
                        in: 11.0...20.0,
                        step: 1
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
                    AdjustmentButtons(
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
                    AdjustmentButtons(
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
                Picker("グリッドの列数", selection: Binding(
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
                    AdjustmentButtons(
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

                Toggle("グリッドのタイルをバックグラウンドで事前読み込み", isOn: Binding(
                    get: { store.powerSettings.prewarmFavoriteTabs },
                    set: { enabled in store.updatePowerSettings { $0.prewarmFavoriteTabs = enabled } }
                ))
                if let blocker = store.startupPrewarmBlocker {
                    Text(blocker.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("事前読み込み後にタイルを凍結して待機", isOn: Binding(
                    get: { store.powerSettings.freezePrewarmedFavorites },
                    set: { enabled in store.updatePowerSettings { $0.freezePrewarmedFavorites = enabled } }
                ))
                .disabled(!store.isFavoriteFreezeAvailable)
                if !store.isFavoriteFreezeAvailable {
                    Text("凍結は現在使えません。「分離された WebKit Private SPI を有効化」がオフか、セーフモードです。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("凍結待機中のタイル", value: "\(store.warmFrozenTabIDs.count) 件")
                Toggle("ポインタを重ねたタイルを先読み", isOn: Binding(
                    get: { store.powerSettings.hoverPrewarmFavorites },
                    set: { enabled in store.updatePowerSettings { $0.hoverPrewarmFavorites = enabled } }
                ))

                Toggle("グリッドのタイルを自動休止の対象外にする", isOn: Binding(
                    get: { store.powerSettings.excludeFavoritesFromIdleSleep },
                    set: { enabled in store.updatePowerSettings { $0.excludeFavoritesFromIdleSleep = enabled } }
                ))

                Toggle("バックグラウンドタブのメディア再生を一時停止", isOn: Binding(
                    get: { store.powerSettings.pauseMediaInBackgroundTabs },
                    set: { enabled in store.updatePowerSettings { $0.pauseMediaInBackgroundTabs = enabled } }
                ))

                Toggle("スペース切替時に非表示スペースのタブを解放", isOn: Binding(
                    get: { store.powerSettings.sleepHiddenSpacesOnSwitch },
                    set: { enabled in store.updatePowerSettings { $0.sleepHiddenSpacesOnSwitch = enabled } }
                ))

                Toggle("バッテリー駆動・発熱時に省電力設定を自動強化", isOn: Binding(
                    get: { store.powerSettings.adaptiveBatteryPowerSaving },
                    set: { enabled in store.updatePowerSettings { $0.adaptiveBatteryPowerSaving = enabled } }
                ))

                Toggle("Mac のスリープ時に Arch を自動終了", isOn: Binding(
                    get: { store.powerSettings.quitOnSystemSleep },
                    set: { enabled in store.updatePowerSettings { $0.quitOnSystemSleep = enabled } }
                ))

                Text("電源アダプタ接続時は軽快さを優先し、バッテリー駆動・低電力モード・発熱時のみ裏タブのアニメーション凍結や事前読み込み上限を自動調整します。低電力モード中の暖気は「常に暖気」のタイルとホバー時だけになります。音声再生中のタブは常に保護されます。")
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

            Section("現在の電源状態とメモリ使用状況") {
                LabeledContent("検出中の電源プロファイル") {
                    Text(store.systemPowerProfile.localizedSummary)
                        .foregroundStyle(.secondary)
                }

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

