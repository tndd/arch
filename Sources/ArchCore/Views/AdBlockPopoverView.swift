import SwiftUI

public struct AdBlockPopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    @State private var draftFilters: String = ""
    @State private var showCustomFilters: Bool = false

    public init(store: BrowserStore, embeddedInSettings: Bool = false) {
        self.store = store
        self.embeddedInSettings = embeddedInSettings
    }

    private var activeHost: String? {
        store.activeHost
    }

    private var isActiveOnSite: Bool {
        store.adBlockSettings.isActive(forHost: activeHost)
    }

    private var blockedOnPage: Int {
        guard let tab = store.activeTab else { return 0 }
        return store.runtimeState(for: tab.id)?.blockedCount ?? 0
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header & Power Button
            HStack(spacing: 12) {
                Button {
                    if activeHost != nil && !embeddedInSettings {
                        store.toggleAdBlockForCurrentSite()
                    } else {
                        store.updateAdBlockSettings { $0.isEnabled.toggle() }
                    }
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(
                            (embeddedInSettings ? store.adBlockSettings.isEnabled : isActiveOnSite) ? Color.green : Color.gray.opacity(0.6),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help(activeHost != nil && !embeddedInSettings ? "\(activeHost!) の広告ブロックを切り替え" : "広告ブロック全体を切り替え")

                VStack(alignment: .leading, spacing: 2) {
                    Text("Arch 広告ブロック")
                        .font(.headline)
                    if let host = activeHost, !embeddedInSettings {
                        Text(isActiveOnSite ? "\(host) で有効" : "\(host) で一時停止中")
                            .font(.caption)
                            .foregroundStyle(isActiveOnSite ? .green : .secondary)
                    } else {
                        Text(store.adBlockSettings.isEnabled ? "保護が有効です" : "保護は一時停止中です")
                            .font(.caption)
                            .foregroundStyle(store.adBlockSettings.isEnabled ? .green : .secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(blockedOnPage)")
                        .font(.title3.monospacedDigit().bold())
                    Text("非表示件数")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Global Master Switch & Filter Categories
            VStack(alignment: .leading, spacing: 8) {
                Toggle("広告ブロックを有効化（全体）", isOn: Binding(
                    get: { store.adBlockSettings.isEnabled },
                    set: { value in store.updateAdBlockSettings { $0.isEnabled = value } }
                ))
                .font(.subheadline.weight(.medium))

                Group {
                    Toggle("広告ネットワーク・バナーをブロック", isOn: Binding(
                        get: { store.adBlockSettings.blockAds },
                        set: { value in store.updateAdBlockSettings { $0.blockAds = value } }
                    ))
                    Toggle("トラッカー・アクセス解析をブロック", isOn: Binding(
                        get: { store.adBlockSettings.blockTrackers },
                        set: { value in store.updateAdBlockSettings { $0.blockTrackers = value } }
                    ))
                    Toggle("Cookie 同意バナー・煩わしい要素を非表示", isOn: Binding(
                        get: { store.adBlockSettings.blockAnnoyances },
                        set: { value in store.updateAdBlockSettings { $0.blockAnnoyances = value } }
                    ))
                }
                .font(.callout)
                .disabled(!store.adBlockSettings.isEnabled)
            }

            HStack {
                Text("WebKit ネイティブルール数: \(store.compiledRuleCount)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(showCustomFilters ? "カスタムフィルタを閉じる" : "カスタムフィルタ…") {
                    showCustomFilters.toggle()
                }
                .font(.caption)
                .buttonStyle(.link)
            }

            if showCustomFilters {
                VStack(alignment: .leading, spacing: 6) {
                    Text("uBlock / ABP 形式（||domain.com^ または ##.selector）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    TextEditor(text: $draftFilters)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: embeddedInSettings ? 140 : 110)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                        )

                    HStack {
                        Spacer()
                        Button("適用して再読み込み") {
                            store.updateAdBlockSettings({ $0.customFilters = draftFilters }, reloadActive: true)
                            store.showToast("広告ブロックのカスタムフィルタを更新しました")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(embeddedInSettings ? 0 : 16)
        .frame(width: embeddedInSettings ? nil : 310)
        .frame(maxWidth: embeddedInSettings ? .infinity : nil, alignment: .leading)
        .onAppear {
            draftFilters = store.adBlockSettings.customFilters
        }
    }
}
