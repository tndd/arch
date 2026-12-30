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

    private var isVisuallyActive: Bool {
        currentConfig.isActive(systemIsDark: store.isSystemDarkMode)
    }

    private var activationSummary: String {
        switch currentConfig.activation {
        case .off:
            return "強制ダークモードは無効です"
        case .auto:
            return store.isSystemDarkMode
                ? "macOS の外観に連動 — 有効（システム：ダーク）"
                : "macOS の外観に連動 — 停止中（システム：ライト）"
        case .on:
            return "macOS の外観にかかわらず常に有効です"
        }
    }

    public var body: some View {
        let isFlexibleWidth = embeddedInSettings || embeddedInControlCenter
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(
                        systemName: currentConfig.activation == .auto
                            ? "circle.lefthalf.filled"
                            : (isVisuallyActive ? "moon.fill" : "moon")
                    )
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isVisuallyActive ? .yellow : .secondary)
                    Text("強制ダークモード")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                }

                PanelSegmentedControl(
                    options: DarkModeActivation.allCases,
                    selection: Binding(
                        get: { currentConfig.activation },
                        set: { value in mutateCurrent { $0.activation = value } }
                    ),
                    title: \.localizedTitle
                )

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

                sliderRow(
                    title: "明るさ",
                    value: currentConfig.brightness,
                    range: 50...150,
                    unit: "%"
                ) { newValue in
                    mutateCurrent { $0.brightness = newValue }
                }

                sliderRow(
                    title: "コントラスト",
                    value: currentConfig.contrast,
                    range: 50...150,
                    unit: "%"
                ) { newValue in
                    mutateCurrent { $0.contrast = newValue }
                }

                sliderRow(
                    title: "セピア",
                    value: currentConfig.sepia,
                    range: 0...100,
                    unit: "%"
                ) { newValue in
                    mutateCurrent { $0.sepia = newValue }
                }

                sliderRow(
                    title: "グレースケール",
                    value: currentConfig.grayscale,
                    range: 0...100,
                    unit: "%"
                ) { newValue in
                    mutateCurrent { $0.grayscale = newValue }
                }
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
                    Text("ダークモード有効時に即座に適用されます：")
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

    private func sliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            Text("\(Int(value.rounded()))\(unit)")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 38, alignment: .trailing)
            AdjustmentButtons(
                value: Binding(
                    get: { value },
                    set: { onChange($0) }
                ),
                in: range,
                step: 1
            )
        }
    }
}
