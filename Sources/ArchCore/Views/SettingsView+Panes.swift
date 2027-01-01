import AppKit
import SwiftUI

extension SettingsView {
    internal var appearanceTab: some View {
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

    internal var translationTab: some View {
        Form {
            Section("オンデバイス翻訳") {
                Picker("既定の翻訳先言語", selection: Binding(
                    get: { store.translator.settings.targetLanguage },
                    set: { code in store.translator.updateSettings { $0.targetLanguage = code } }
                )) {
                    ForEach(TranslationLanguageOption.supportedTargets) { lang in
                        Text(lang.displayName).tag(lang.code)
                    }
                }

                Picker("外国語ページを開いたときの動作", selection: Binding(
                    get: { store.translator.settings.behavior },
                    set: { mode in store.translator.updateSettings { $0.behavior = mode } }
                )) {
                    ForEach(TranslationBehavior.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Text(store.translator.settings.behavior.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("常に自動翻訳するサイト") {
                let domains = Array(store.translator.settings.alwaysTranslateDomains).sorted()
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
                                store.translator.setRule(.inheritDefault, forHost: domain)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }

            Section("翻訳しないサイト") {
                let domains = Array(store.translator.settings.neverTranslateDomains).sorted()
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
                                store.translator.setRule(.inheritDefault, forHost: domain)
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

    private static func flowArchiveLabel(_ hours: Int) -> String {
        switch hours {
        case 0: return "しない"
        case ..<48: return "\(hours) 時間後"
        default: return "\(hours / 24) 日後"
        }
    }

    // MARK: - Power Pane

    internal var powerTab: some View {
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

            Section("フローの自動整理") {
                Picker("使っていないタブをアーカイブ", selection: Binding(
                    get: { store.powerSettings.flowArchiveHours },
                    set: { hours in store.updatePowerSettings { $0.flowArchiveHours = hours } }
                )) {
                    ForEach(PowerSettings.flowArchiveHourOptions, id: \.self) { hours in
                        Text(Self.flowArchiveLabel(hours)).tag(hours)
                    }
                }
                Text("最後に見てから時間が経ったフローのタブを閉じ、履歴の「アーカイブ」へ移します。30 日間は開き直せます。表示中・再生中のタブ、ストックとグリッドは対象外です。")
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
