import SwiftUI

// MARK: - Experimental & Developer Pane

internal struct ExperimentalSettingsTabView: View {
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
