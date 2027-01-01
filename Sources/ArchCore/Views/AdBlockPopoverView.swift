import SwiftUI

public struct AdBlockPopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInSettings: Bool
    public let embeddedInControlCenter: Bool
    @State private var draftFilters: String = ""
    @State private var showCustomFilters: Bool = false

    public init(
        store: BrowserStore,
        embeddedInSettings: Bool = false,
        embeddedInControlCenter: Bool = false
    ) {
        self.store = store
        self.embeddedInSettings = embeddedInSettings
        self.embeddedInControlCenter = embeddedInControlCenter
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
        let isFlexibleWidth = embeddedInSettings || embeddedInControlCenter
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            // ヘッダー＆電源ボタン
            HStack(spacing: 12) {
                Button {
                    if activeHost != nil && !embeddedInSettings {
                        store.toggleAdBlockForCurrentSite()
                    } else {
                        store.updateAdBlockSettings { $0.isEnabled.toggle() }
                    }
                } label: {
                    let active = embeddedInSettings ? store.adBlockSettings.isEnabled : isActiveOnSite
                    Image(systemName: "power")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(
                            active ? Color.green : Color.primary.opacity(0.24),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help(activeHost != nil && !embeddedInSettings ? L10n.tr("\(activeHost!) の広告ブロックを切り替え") : L10n.tr("広告ブロック全体を切り替え"))

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Arch 広告ブロック"))
                        .font(.system(size: 13.5, weight: .semibold))
                    if let host = activeHost, !embeddedInSettings {
                        Text(isActiveOnSite ? L10n.tr("\(host) で有効") : L10n.tr("\(host) で一時停止中"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(isActiveOnSite ? .green : .secondary)
                            .lineLimit(1)
                    } else {
                        Text(store.adBlockSettings.isEnabled ? L10n.tr("保護が有効です") : L10n.tr("保護は一時停止中です"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(store.adBlockSettings.isEnabled ? .green : .secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(blockedOnPage)")
                        .font(.system(size: 18, weight: .bold).monospacedDigit())
                    Text(L10n.tr("非表示件数"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            // 全体スイッチ＆カテゴリ設定（独自トグルで統一）
            VStack(spacing: 0) {
                toggleRow(
                    title: L10n.tr("広告ブロックを有効化（全体）"),
                    isEmphasis: true,
                    isOn: Binding(
                        get: { store.adBlockSettings.isEnabled },
                        set: { value in store.updateAdBlockSettings { $0.isEnabled = value } }
                    )
                )

                Divider().opacity(0.5).padding(.horizontal, 11)

                Group {
                    toggleRow(
                        title: L10n.tr("広告ネットワーク・バナーをブロック"),
                        isOn: Binding(
                            get: { store.adBlockSettings.blockAds },
                            set: { value in store.updateAdBlockSettings { $0.blockAds = value } }
                        )
                    )
                    Divider().opacity(0.4).padding(.horizontal, 11)
                    toggleRow(
                        title: L10n.tr("トラッカー・アクセス解析をブロック"),
                        isOn: Binding(
                            get: { store.adBlockSettings.blockTrackers },
                            set: { value in store.updateAdBlockSettings { $0.blockTrackers = value } }
                        )
                    )
                    Divider().opacity(0.4).padding(.horizontal, 11)
                    toggleRow(
                        title: L10n.tr("Cookie 同意バナー・煩わしい要素を非表示"),
                        isOn: Binding(
                            get: { store.adBlockSettings.blockAnnoyances },
                            set: { value in store.updateAdBlockSettings { $0.blockAnnoyances = value } }
                        )
                    )
                }
                .disabled(!store.adBlockSettings.isEnabled)
                .opacity(store.adBlockSettings.isEnabled ? 1.0 : 0.48)
            }
            .background(Color.primary.opacity(0.045), in: cardShape)
            .overlay(cardShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

            HStack {
                Text(L10n.tr("WebKit ネイティブルール数: \(store.compiledRuleCount)"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(showCustomFilters ? L10n.tr("カスタムフィルタを閉じる") : L10n.tr("カスタムフィルタ…")) {
                    showCustomFilters.toggle()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
            }

            if showCustomFilters {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("uBlock / ABP 形式（||domain.com^ または ##.selector）"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)

                    TextEditor(text: $draftFilters)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: embeddedInSettings ? 140 : 108)
                        .padding(4)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                        )

                    HStack {
                        Spacer()
                        Button(L10n.tr("適用して再読み込み")) {
                            store.updateAdBlockSettings({ $0.customFilters = draftFilters }, reloadActive: true)
                            store.showToast(L10n.tr("広告ブロックのカスタムフィルタを更新しました"))
                        }
                        .buttonStyle(PanelButtonStyle(prominent: true, compact: true))
                    }
                }
            }
        }
        .padding(embeddedInSettings ? 0 : 14)
        .frame(width: isFlexibleWidth ? nil : 330)
        .frame(maxWidth: isFlexibleWidth ? .infinity : nil, alignment: .leading)
        .onAppear {
            draftFilters = store.adBlockSettings.customFilters
        }
    }

    private func toggleRow(
        title: String,
        isEmphasis: Bool = false,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: isEmphasis ? 12.5 : 12, weight: isEmphasis ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 8)
            PanelToggleSwitch(isOn: isOn, tint: .green, accessibilityLabel: title)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }
}
