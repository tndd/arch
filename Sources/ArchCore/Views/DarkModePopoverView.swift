import SwiftUI

public struct DarkModePopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    public let embeddedInControlCenter: Bool
    @State private var scope: Scope = .site
    @State private var showCustomCSS: Bool = false

    private enum Scope: String, CaseIterable, Identifiable {
        case site = "このサイト"
        case global = "全体"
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
        _scope = State(initialValue: (!embeddedInSettings && store.activeHost != nil) ? .site : .global)
    }

    private var activeHost: String? {
        store.activeHost
    }

    private var isEditingSite: Bool {
        scope == .site && activeHost != nil
    }

    private var currentConfig: DarkModeSiteConfig {
        if isEditingSite {
            return store.darkModeSettings.effectiveConfig(forHost: activeHost)
        }
        return store.darkModeSettings.global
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
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: currentConfig.lastMode.symbolName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(currentConfig.isEnabled ? .yellow : .secondary)
                    Text("ページの配色")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    PanelToggleSwitch(
                        isOn: Binding(
                            get: { currentConfig.isEnabled },
                            set: { isOn in mutateCurrent { $0.isEnabled = isOn } }
                        ),
                        accessibilityLabel: "ページの配色"
                    )
                }

                PanelSegmentedControl(
                    options: DarkModeActivation.modes,
                    selection: Binding(
                        get: { currentConfig.lastMode },
                        set: { value in mutateCurrent { $0.activation = value } }
                    ),
                    title: \.localizedTitle,
                    symbol: \.symbolName
                )
                .disabled(!currentConfig.isEnabled)

                Text(activationSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if let host = activeHost {
                VStack(alignment: .leading, spacing: 6) {
                    PanelSegmentedControl(
                        options: Scope.allCases,
                        selection: $scope,
                        title: { $0 == .site ? host : "全体（デフォルト）" }
                    )

                    if scope == .site && store.darkModeSettings.hasOverride(forHost: host) {
                        HStack {
                            Text("このサイト専用の設定を使用中")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("全体設定に戻す") {
                                store.resetDarkModeOverrideForCurrentSite()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                // 変換方式の違いはダーク配色にだけある。
                if currentConfig.lastMode != .light {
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
                }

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
        }
        .padding(embeddedInSettings ? 0 : 14)
        .frame(width: isFlexibleWidth ? nil : 330)
        .frame(maxWidth: isFlexibleWidth ? .infinity : nil, alignment: .leading)
        .onChange(of: activeHost) { _, newHost in
            if !embeddedInSettings {
                scope = (newHost != nil) ? .site : .global
            }
        }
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
