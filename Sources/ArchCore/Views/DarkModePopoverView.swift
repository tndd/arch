import SwiftUI

/// ページの配色の設定。一番上の切り替えで「すべてのサイト」か「このサイトだけ」を選び、下の項目はすべて選んだ方に効く。
/// このサイト専用のときは全体を青く囲み、どちらを変えているかをひと目で分かるようにする。
public struct DarkModePopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    public let embeddedInControlCenter: Bool
    @State private var showsDetails: Bool
    /// 専用設定を残したまま全体を編集しているサイト。別のサイトに移ると選び直す。
    @State private var editingGlobalFor: String?

    private enum Scope: String, CaseIterable, Identifiable {
        case all, site
        var id: String { rawValue }
        var symbolName: String { self == .all ? "globe" : "pin.fill" }
        var isSite: Bool { self == .site }
    }

    public init(
        store: BrowserStore,
        embeddedInSettings: Bool = false,
        embeddedInControlCenter: Bool = false,
        showsDetails: Bool = false
    ) {
        self.store = store
        self.embeddedInSettings = embeddedInSettings
        self.embeddedInControlCenter = embeddedInControlCenter
        _showsDetails = State(initialValue: embeddedInSettings || showsDetails)
    }

    /// 設定画面では全体だけを扱う。
    private var activeHost: String? {
        embeddedInSettings ? nil : store.activeHost
    }

    private var isEditingSite: Bool {
        activeHost != editingGlobalFor && store.darkModeSettings.hasSiteRule(forHost: activeHost)
    }

    private var currentConfig: DarkModeSiteConfig {
        store.darkModeSettings.effectiveConfig(forHost: isEditingSite ? activeHost : nil)
    }

    private func mutateCurrent(_ transform: (inout DarkModeSiteConfig) -> Void) {
        if isEditingSite {
            store.updateDarkModeForCurrentSite(transform)
        } else {
            store.updateDarkModeGlobal(transform)
        }
    }

    private func setEnabled(_ isOn: Bool) {
        if isEditingSite {
            store.setSiteOnlyDarkModeEnabled(isOn)
        } else {
            store.updateDarkModeGlobal { $0.isEnabled = isOn }
        }
    }

    public var body: some View {
        let isFlexibleWidth = embeddedInSettings || embeddedInControlCenter
        let frameShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            header

            if let host = activeHost {
                scopePicker(host)
            }

            VStack(alignment: .leading, spacing: 12) {
                modePicker

                VStack(alignment: .leading, spacing: 10) {
                    adjustmentRow(L10n.tr("明るさ"), \.brightness, in: 50...150)
                    adjustmentRow(L10n.tr("コントラスト"), \.contrast, in: 50...150)
                    adjustmentRow(L10n.tr("セピア"), \.sepia, in: 0...100)
                    adjustmentRow(L10n.tr("グレースケール"), \.grayscale, in: 0...100)
                }

                detailsHeader

                if showsDetails {
                    details
                }
            }
            .disabled(!currentConfig.isEnabled)
            .opacity(currentConfig.isEnabled ? 1.0 : 0.48)

            if embeddedInSettings, !store.darkModeSettings.configuredHosts.isEmpty {
                Divider().opacity(0.5)
                siteList
            }
        }
        .padding(embeddedInSettings ? 0 : 12)
        .background {
            if isEditingSite {
                frameShape.fill(Color.accentColor.opacity(0.10))
                    .overlay(frameShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1))
            }
        }
        .padding(embeddedInSettings ? 0 : 6)
        .onChange(of: activeHost) { _, _ in editingGlobalFor = nil }
        .frame(width: isFlexibleWidth ? nil : 330)
        .frame(maxWidth: isFlexibleWidth ? .infinity : nil, alignment: .leading)
    }

    private var switchLabel: String {
        let target = (isEditingSite ? activeHost : nil) ?? L10n.tr("すべてのサイト")
        return L10n.tr("\(target)のページの配色")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: currentConfig.lastMode.symbolName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(currentConfig.isEnabled ? .yellow : .secondary)
            Text(L10n.tr("ページの配色"))
                .font(.system(size: 13.5, weight: .semibold))
            Spacer(minLength: 6)
            PanelToggleSwitch(
                isOn: Binding(get: { currentConfig.isEnabled }, set: { setEnabled($0) }),
                accessibilityLabel: switchLabel
            )
        }
    }

    private func scopePicker(_ host: String) -> some View {
        let selection = Binding<Scope>(
            get: { isEditingSite ? .site : .all },
            set: { scope in
                editingGlobalFor = scope.isSite ? nil : host
                if scope.isSite && !store.darkModeSettings.hasSiteRule(forHost: host) {
                    store.setDarkModeUsesSiteTheme(true)
                }
            }
        )
        let title: (Scope) -> String = { $0.isSite ? L10n.tr("\(host) だけ") : L10n.tr("すべてのサイト") }

        return VStack(alignment: .leading, spacing: 7) {
            PanelSegmentedControl(
                options: Scope.allCases, selection: selection, title: title,
                symbol: \.symbolName, emphasized: \.isSite
            )
            .help(host)

            if store.darkModeSettings.hasSiteRule(forHost: host) {
                HStack(spacing: 8) {
                    Text(isEditingSite ? L10n.tr("ここでの変更は、このサイトだけに効きます") : L10n.tr("このサイトには専用設定があります"))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button {
                        editingGlobalFor = nil
                        store.setDarkModeUsesSiteTheme(false)
                    } label: {
                        Label(L10n.tr("共通に戻す"), systemImage: "arrow.uturn.backward")
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fontWeight(.medium)
                }
                .font(.system(size: 11))
            }
        }
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSegmentedControl(
                options: DarkModeActivation.modes,
                selection: Binding(
                    get: { currentConfig.lastMode },
                    set: { value in mutateCurrent { $0.selectMode(value) } }
                ),
                title: \.localizedTitle,
                symbol: \.symbolName
            )
            if currentConfig.lastMode == .auto {
                Text(L10n.tr("macOS の外観に合わせます（いまは\(store.isSystemDarkMode ? L10n.tr("ダーク") : L10n.tr("ライト"))）"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 畳んでいる間も、中に既定と違う値があることを示す。
    private var hasHiddenChanges: Bool {
        let config = currentConfig
        return config.strategy != .dynamic || !config.customCSS.isEmpty
    }

    private var detailsHeader: some View {
        HStack(spacing: 8) {
            Button {
                showsDetails.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .rotationEffect(.degrees(showsDetails ? 90 : 0))
                    Text(L10n.tr("詳細"))
                        .font(.system(size: 12, weight: .medium))
                    if !showsDetails, hasHiddenChanges {
                        Text(L10n.tr("変更あり"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsDetails ? L10n.tr("開いています") : L10n.tr("閉じています"))

            Button(L10n.tr("値をリセット")) {
                mutateCurrent {
                    $0.brightness = 100
                    $0.contrast = 100
                    $0.sepia = 0
                    $0.grayscale = 0
                }
            }
            .buttonStyle(PanelButtonStyle(compact: true))
            .help(L10n.tr("明るさ・コントラスト・セピア・グレースケールを既定に戻す"))
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("変換方式"))
                    .font(.system(size: 12))
                Spacer()
                PanelSegmentedControl(
                    options: DarkModeStrategy.allCases,
                    selection: Binding(
                        get: { currentConfig.strategy },
                        set: { value in mutateCurrent { $0.strategy = value } }
                    ),
                    title: \.localizedTitle,
                    compact: true
                )
                .frame(width: 184)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.tr("カスタム CSS"))
                        .font(.system(size: 12))
                    Spacer()
                    if currentConfig.lastMode == .auto {
                        Text(L10n.tr("ダーク表示中のみ"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                TextEditor(text: Binding(
                    get: { currentConfig.customCSS },
                    set: { store.updateCustomCSSForCurrentContext($0, sharedOnly: !isEditingSite) }
                ))
                .accessibilityLabel(L10n.tr("カスタム CSS"))
                .font(.system(size: 11, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: embeddedInSettings ? 110 : 72)
                .padding(4)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )
            }
        }
    }

    /// 全体と異なる設定を持つサイトの一覧。
    private var siteList: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.tr("サイト別の設定"))
                .font(.system(size: 12, weight: .medium))
            ForEach(store.darkModeSettings.configuredHosts, id: \.self) { host in
                HStack(spacing: 8) {
                    Text(host)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(siteSummary(host))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        store.removeDarkModeSite(host)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("このサイトの設定を消して、全体に合わせる"))
                    .accessibilityLabel(L10n.tr("\(host) の設定を削除"))
                }
            }
        }
    }

    private func siteSummary(_ host: String) -> String {
        let settings = store.darkModeSettings
        let state = settings.siteStates[host].map { $0 ? L10n.tr("オン") : L10n.tr("オフ") }
        return [state, settings.hasOverride(forHost: host) ? L10n.tr("専用の色調") : nil].compactMap { $0 }.joined(separator: L10n.tr("・"))
    }

    private func adjustmentRow(
        _ title: String,
        _ keyPath: WritableKeyPath<DarkModeSiteConfig, Double>,
        in bounds: ClosedRange<Double>
    ) -> some View {
        AdjustmentSlider(
            title: title,
            value: Binding(
                get: { currentConfig[keyPath: keyPath] },
                set: { newValue in mutateCurrent { $0[keyPath: keyPath] = newValue } }
            ),
            bounds: bounds,
            step: 5
        )
    }
}
