import SwiftUI

public struct DarkModePopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    public let embeddedInControlCenter: Bool
    @State private var showCustomCSS: Bool = false

    /// 配色と色調の適用先。
    private enum Scope: String, CaseIterable, Identifiable {
        case all = "すべてのサイト"
        case site = "このサイトのみ"
        var id: String { rawValue }
    }

    public init(
        store: BrowserStore,
        embeddedInSettings: Bool = false,
        embeddedInControlCenter: Bool = false
    ) {
        self.store = store
        self.embeddedInSettings = embeddedInSettings
        self.embeddedInControlCenter = embeddedInControlCenter
    }

    /// 設定画面では全体だけを扱う。
    private var activeHost: String? {
        embeddedInSettings ? nil : store.activeHost
    }

    /// 色調をこのサイト専用にしているか。
    private var isEditingSite: Bool {
        store.darkModeSettings.hasOverride(forHost: activeHost)
    }

    private var currentConfig: DarkModeSiteConfig {
        store.darkModeSettings.effectiveConfig(forHost: activeHost)
    }

    private func mutateCurrent(_ transform: @escaping (inout DarkModeSiteConfig) -> Void) {
        if isEditingSite {
            store.updateDarkModeForCurrentSite(transform)
        } else {
            store.updateDarkModeGlobal(transform)
        }
    }

    private var activationSummary: String {
        switch currentConfig.activation {
        case .off:
            return "ページ本来の配色で表示します"
        case .auto:
            return store.isSystemDarkMode
                ? "macOS の外観に連動 — ダークで表示中"
                : "macOS の外観に連動 — ライトで表示中"
        case .light:
            return "明るいまま、白の強さを和らげます"
        case .on:
            return "macOS の外観にかかわらず常にダークにします"
        }
    }

    public var body: some View {
        let isFlexibleWidth = embeddedInSettings || embeddedInControlCenter
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: currentConfig.lastMode.symbolName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(currentConfig.isEnabled ? .yellow : .secondary)
                Text("ページの配色")
                    .font(.system(size: 13.5, weight: .semibold))
            }

            VStack(spacing: 9) {
                switchRow(
                    "すべてのサイト", symbol: "globe", isOn: store.darkModeSettings.global.isEnabled
                ) { isOn in store.updateDarkModeGlobal { $0.isEnabled = isOn } }

                if let host = activeHost {
                    Divider().opacity(0.5)
                    switchRow(
                        host, symbol: "macwindow", isOn: currentConfig.isEnabled,
                        note: store.darkModeSettings.siteStates[host] == nil ? nil : "全体と別の設定"
                    ) { isOn in store.setDarkModeEnabledForCurrentSite(isOn) }
                }
            }
            .padding(11)
            .background(Color.primary.opacity(0.045), in: cardShape)
            .overlay(cardShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

            if activeHost != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("配色と色調の適用先")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    PanelSegmentedControl(
                        options: Scope.allCases,
                        selection: Binding(
                            get: { isEditingSite ? Scope.site : .all },
                            set: { scope in store.setDarkModeUsesSiteTheme(scope == .site) }
                        ),
                        title: \.rawValue
                    )
                }
                .disabled(!currentConfig.isEnabled)
            }

            VStack(alignment: .leading, spacing: 8) {
                PanelSegmentedControl(
                    options: DarkModeActivation.modes,
                    selection: Binding(
                        get: { currentConfig.lastMode },
                        set: { value in mutateCurrent { $0.selectMode(value) } }
                    ),
                    title: \.localizedTitle,
                    symbol: \.symbolName
                )
                .disabled(!currentConfig.isEnabled)

                Text(activationSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("変換方式")
                        .font(.system(size: 12, weight: .medium))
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

                Divider().opacity(0.5)

                adjustmentRow("明るさ", \.brightness, in: 50...150)

                adjustmentRow("コントラスト", \.contrast, in: 50...150)

                adjustmentRow("セピア", \.sepia, in: 0...100)

                adjustmentRow("グレースケール", \.grayscale, in: 0...100)
            }
            .padding(11)
            .background(Color.primary.opacity(0.045), in: cardShape)
            .overlay(cardShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .disabled(!currentConfig.isEnabled)
            .opacity(currentConfig.isEnabled ? 1.0 : 0.48)

            HStack {
                Button("値をリセット") {
                    mutateCurrent {
                        $0.brightness = 100
                        $0.contrast = 100
                        $0.sepia = 0
                        $0.grayscale = 0
                    }
                }
                .buttonStyle(PanelButtonStyle(compact: true))

                Spacer()

                Button(showCustomCSS ? "カスタム CSS を閉じる" : "カスタム CSS…") {
                    showCustomCSS.toggle()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
            }

            if showCustomCSS {
                VStack(alignment: .leading, spacing: 5) {
                    Text("すぐに適用されます（「自動」ではダーク表示中のみ）：")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { currentConfig.customCSS },
                        set: { newValue in mutateCurrent { $0.customCSS = newValue } }
                    ))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: embeddedInSettings ? 110 : 84)
                    .padding(4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
                }
            }

            if embeddedInSettings, !store.darkModeSettings.configuredHosts.isEmpty {
                Divider().opacity(0.5)
                siteList
            }
        }
        .padding(embeddedInSettings ? 0 : 14)
        .frame(width: isFlexibleWidth ? nil : 330)
        .frame(maxWidth: isFlexibleWidth ? .infinity : nil, alignment: .leading)
    }

    private func switchRow(
        _ title: String, symbol: String, isOn: Bool, note: String? = nil, onChange: @escaping (Bool) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if let note {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            PanelToggleSwitch(isOn: Binding(get: { isOn }, set: onChange), accessibilityLabel: "\(title)のページの配色")
        }
    }

    /// 全体と異なる設定を持つサイトの一覧。
    private var siteList: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("サイト別の設定")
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
                    .help("このサイトの設定を消して、全体に合わせる")
                    .accessibilityLabel("\(host) の設定を削除")
                }
            }
        }
    }

    private func siteSummary(_ host: String) -> String {
        let settings = store.darkModeSettings
        let state = settings.siteStates[host].map { $0 ? "オン" : "オフ" }
        return [state, settings.hasOverride(forHost: host) ? "専用の色調" : nil].compactMap { $0 }.joined(separator: "・")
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
