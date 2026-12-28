import SwiftUI

public struct DarkModePopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    @State private var scope: Scope = .site
    @State private var showCustomCSS: Bool = false

    private enum Scope: String, CaseIterable, Identifiable {
        case site = "このサイト"
        case global = "全体"
        var id: String { rawValue }
    }

    public init(store: BrowserStore, embeddedInSettings: Bool = false) {
        self.store = store
        self.embeddedInSettings = embeddedInSettings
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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(
                        "強制ダークモード",
                        systemImage: currentConfig.activation == .auto
                            ? "circle.lefthalf.filled"
                            : (isVisuallyActive ? "moon.fill" : "moon")
                    )
                    .font(.headline)
                    Spacer()
                }

                Picker("動作モード", selection: Binding(
                    get: { currentConfig.activation },
                    set: { value in mutateCurrent { $0.activation = value } }
                )) {
                    ForEach(DarkModeActivation.allCases) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(activationSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let host = activeHost {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("適用範囲", selection: $scope) {
                        Text(host).tag(Scope.site)
                        Text("全体（デフォルト）").tag(Scope.global)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if scope == .site && store.darkModeSettings.hasOverride(forHost: host) {
                        HStack {
                            Text("このサイト専用の設定を使用中")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("全体設定に戻す") {
                                store.resetDarkModeOverrideForCurrentSite()
                            }
                            .font(.caption2)
                            .buttonStyle(.link)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("変換方式")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Picker("変換方式", selection: Binding(
                        get: { currentConfig.strategy },
                        set: { value in mutateCurrent { $0.strategy = value } }
                    )) {
                        ForEach(DarkModeStrategy.allCases) { strategy in
                            Text(strategy.localizedTitle).tag(strategy)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                }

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
            .disabled(!currentConfig.isEnabled)
            .opacity(currentConfig.isEnabled ? 1.0 : 0.5)

            HStack {
                Button("スライダーをリセット") {
                    mutateCurrent {
                        $0.brightness = 100
                        $0.contrast = 100
                        $0.sepia = 0
                        $0.grayscale = 0
                    }
                }
                .font(.caption)
                .buttonStyle(.borderless)

                Spacer()

                Button(showCustomCSS ? "カスタム CSS を閉じる" : "カスタム CSS…") {
                    showCustomCSS.toggle()
                }
                .font(.caption)
                .buttonStyle(.link)
            }

            if showCustomCSS {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ダークモード有効時に即座に適用されます：")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { currentConfig.customCSS },
                        set: { newValue in mutateCurrent { $0.customCSS = newValue } }
                    ))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: embeddedInSettings ? 110 : 80)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                    )
                }
            }
        }
        .padding(embeddedInSettings ? 0 : 16)
        .frame(width: embeddedInSettings ? nil : 310)
        .frame(maxWidth: embeddedInSettings ? .infinity : nil, alignment: .leading)
        .onAppear {
            scope = (!embeddedInSettings && activeHost != nil) ? .site : .global
        }
    }

    private func sliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption)
                Spacer()
                Text("\(Int(value.rounded()))\(unit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            AdjustmentButtons(
                value: Binding(
                    get: { value },
                    set: { onChange($0) }
                ),
                in: range,
                step: 1
            )
            .controlSize(.small)
        }
    }
}
