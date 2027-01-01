import SwiftUI

public struct SiteControlPopoverView: View {
    @Bindable public var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredTab: SiteControlTab?

    public init(store: BrowserStore) {
        self.store = store
    }

    private var activeHost: String? {
        store.activeHost
    }

    private var isAdBlockActive: Bool {
        store.adBlockSettings.isActive(forHost: activeHost)
    }

    private var effectiveDarkConfig: DarkModeSiteConfig {
        store.darkModeSettings.effectiveConfig(forHost: activeHost)
    }

    private var darkModeStatusSubtitle: String {
        switch effectiveDarkConfig.activation {
        case .off:
            return store.darkModeSettings.global.isEnabled ? "このサイトではオフ" : "オフ"
        case .auto:
            return store.isSystemDarkMode ? "ダークで表示中" : "ライトで表示中"
        case .light:
            return "白を和らげる"
        case .on:
            return "常にダーク"
        }
    }

    private var blockedOnPage: Int {
        guard let tab = store.activeTab else { return 0 }
        return store.runtimeState(for: tab.id)?.blockedCount ?? 0
    }

    private var connectionSubtitle: String {
        if store.activeURLString.isEmpty {
            return "ページを開いていません"
        }
        return store.activeURLString.hasPrefix("https://") ? "安全な接続（HTTPS）" : "標準接続"
    }

    private static func localizedLanguageLabel(for code: String) -> String {
        switch code {
        case "ja": return "日本語"
        case "en": return "英語"
        case "zh-Hans": return "中国語（簡体）"
        case "zh-Hant": return "中国語（繁体）"
        case "ko": return "韓国語"
        case "fr": return "フランス語"
        case "de": return "ドイツ語"
        case "es": return "スペイン語"
        case "it": return "イタリア語"
        case "pt": return "ポルトガル語"
        default:
            return PageTranslationEngine.languageDisplayName(for: code)
        }
    }

    private static var languageMenuOptions: [(value: String, title: String)] {
        TranslationLanguageOption.supportedTargets.map { ($0.code, localizedLanguageLabel(for: $0.code)) }
    }

    @Namespace private var selectionPill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 上部セグメントタブバー（高さを厳密固定し、タブ切替時の NSPopover 高さ変化でふらつかないようにする #142）
            let barShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            HStack(spacing: 3) {
                ForEach(SiteControlTab.allCases) { tab in
                    let isSelected = store.siteControlActiveTab == tab
                    let isHovered = hoveredTab == tab
                    let pillShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                    Button {
                        selectTab(tab)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.localizedTitle)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .padding(.horizontal, 4)
                        .background {
                            if isSelected {
                                ArchSelectionPill(namespace: selectionPill)
                            } else if isHovered {
                                pillShape.fill(Color.primary.opacity(0.06))
                            }
                        }
                        .contentShape(pillShape)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                    }
                }
            }
            .animation(reduceMotion ? nil : ArchMetrics.transition, value: store.siteControlActiveTab)
            .padding(3)
            .background(Color.primary.opacity(0.06), in: barShape)
            .overlay(barShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
                .opacity(0.6)

            Group {
                switch store.siteControlActiveTab {
                case .overview:
                    overviewContent
                case .passwords:
                    BitwardenPopoverView(store: store, embeddedInControlCenter: true)
                case .adBlock:
                    AdBlockPopoverView(store: store, embeddedInControlCenter: true)
                case .darkMode:
                    DarkModePopoverView(store: store, embeddedInControlCenter: true)
                }
            }
            .transaction { $0.animation = nil }
        }
        .foregroundStyle(.primary)
        .frame(width: 396, alignment: .top)
        .background(ArchGlassSurface(theme: .from(store: store), panel: true))
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: store.siteControlActiveTab) { _, _ in
            hoveredTab = nil
        }
    }

    private func selectTab(_ tab: SiteControlTab) {
        guard store.siteControlActiveTab != tab else { return }
        hoveredTab = nil
        store.siteControlActiveTab = tab
    }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // サイトヘッダー＋クイック操作
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                    FaviconView(
                        host: activeHost,
                        iconURL: store.activeTab?.faviconURL,
                        fallbackText: store.activeTab?.displayTitle ?? "A",
                        size: 18,
                        isDarkBackground: colorScheme == .dark
                    )
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(activeHost ?? "開いているサイトなし")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(connectionSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    Button {
                        store.copyCurrentURL()
                    } label: {
                        Image(systemName: "link")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .disabled(store.activeURLString.isEmpty)
                    .help("URL をコピー (⌘⇧C)")

                    Button {
                        store.openCurrentInSafari()
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .disabled(store.activeURL == nil)
                    .help("Safari で開く (⌘⇧O)")
                }
            }

            // ページ拡大率（一体型コントロール）
            let surfaceShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "textformat.size")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                    Text("ページ拡大率")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Button {
                        store.zoomOutActiveTab()
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .help("縮小 (⌘-)")

                    Button {
                        store.resetZoomActiveTab()
                    } label: {
                        Text("\(Int((store.activePageZoom * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .frame(minWidth: 40)
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .help("標準サイズに戻す (⌘0)")

                    Button {
                        store.zoomInActiveTab()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .help("拡大 (⌘+)")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.045), in: surfaceShape)
            .overlay(surfaceShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

            // サイト機能グループ（全行でアイコンと右端の操作部品の位置を揃える）
            VStack(alignment: .leading, spacing: 6) {
                Text("サイト機能")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)

                VStack(spacing: 0) {
                    darkModeControlRow

                    rowDivider

                    adBlockControlRow

                    if store.bitwardenSettings.isEnabled {
                        rowDivider
                        bitwardenControlRow
                    }

                    rowDivider

                    translationControlRow
                }
                .clipShape(surfaceShape)
                .background(Color.primary.opacity(0.045), in: surfaceShape)
                .overlay(surfaceShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
        }
        .padding(14)
    }

    private var rowDivider: some View {
        Divider()
            .opacity(0.5)
            .padding(.leading, 48)
    }

    private func extensionRow<Control: View>(
        icon: String,
        iconColor: Color,
        iconTintActive: Bool,
        title: String,
        subtitle: String,
        detailHelp: String,
        onOpenDetail: @escaping () -> Void,
        @ViewBuilder control: () -> Control
    ) -> some View {
        NavigationRow(help: detailHelp, action: onOpenDetail) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(iconTintActive ? iconColor : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    iconTintActive ? iconColor.opacity(0.15) : Color.primary.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(0)

            Spacer(minLength: 6)

            control()
                // 操作部品の隙間や無効なボタンを押しても、画面が移らないようにする。
                .contentShape(Rectangle())
                .onTapGesture {}
                .layoutPriority(1)
        }
    }

    private var adBlockControlRow: some View {
        extensionRow(
            icon: isAdBlockActive ? "shield.lefthalf.filled" : "shield.slash",
            iconColor: .green,
            iconTintActive: isAdBlockActive,
            title: "Arch 広告ブロック",
            subtitle: isAdBlockActive ? "有効・\(blockedOnPage) 件ブロック" : "このサイトで一時停止中",
            detailHelp: "広告ブロックの詳細設定",
            onOpenDetail: {
                selectTab(.adBlock)
            }
        ) {
            PanelToggleSwitch(
                isOn: Binding(
                    get: { isAdBlockActive },
                    set: { _ in store.toggleAdBlockForCurrentSite() }
                ),
                tint: .green,
                accessibilityLabel: "広告ブロック"
            )
        }
    }

    private var darkModeControlRow: some View {
        extensionRow(
            icon: effectiveDarkConfig.lastMode.symbolName,
            iconColor: .yellow,
            iconTintActive: effectiveDarkConfig.isEnabled,
            title: "ページの配色",
            subtitle: darkModeStatusSubtitle,
            detailHelp: "ページの配色の詳細調整",
            onOpenDetail: {
                selectTab(.darkMode)
            }
        ) {
            HStack(spacing: 8) {
                PanelSegmentedControl(
                    options: DarkModeActivation.modes,
                    selection: Binding(
                        get: { effectiveDarkConfig.lastMode },
                        set: { mode in store.updateDarkModeForCurrentContext { $0.selectMode(mode) } }
                    ),
                    title: \.localizedTitle,
                    symbol: \.symbolName,
                    iconOnly: true,
                    compact: true
                )
                .frame(width: 102)
                .disabled(!effectiveDarkConfig.isEnabled)

                PanelToggleSwitch(
                    isOn: Binding(
                        get: { effectiveDarkConfig.isEnabled },
                        set: { isOn in store.setDarkModeEnabledForCurrentSite(isOn) }
                    ),
                    tint: .green,
                    accessibilityLabel: "このサイトのページの配色"
                )
            }
        }
    }

    private var bitwardenControlRow: some View {
        let matchedCount = store.matchingBitwardenItemsForActiveSite.count
        let subtitle: String = {
            if store.isBitwardenUnlocked {
                return matchedCount > 0 ? "このサイトに \(matchedCount) 件一致" : "解錠中・全 \(store.bitwardenItems.count) 件"
            }
            return store.hasStoredBitwardenKeychainSession ? "ロック中・Touch ID 対応" : "ロック中"
        }()

        return extensionRow(
            icon: store.isBitwardenUnlocked ? "key.fill" : "key",
            iconColor: Color.accentColor,
            iconTintActive: store.isBitwardenUnlocked,
            title: "Bitwarden",
            subtitle: subtitle,
            detailHelp: "パスワードとパスキーを開く",
            onOpenDetail: {
                selectTab(.passwords)
            }
        ) {
            if !store.isBitwardenUnlocked && store.hasStoredBitwardenKeychainSession {
                Button {
                    Task {
                        await store.unlockBitwardenWithTouchID(reopenSiteControlOnPasswords: true)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "touchid")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Touch ID")
                    }
                }
                .buttonStyle(PanelButtonStyle(prominent: true, compact: true))
                .disabled(store.isBitwardenBusy)
            }
        }
    }

    private var translationControlRow: some View {
        let status = store.activeTabTranslationStatus
        let isTranslated: Bool = {
            if case .translated = status { return true }
            return false
        }()
        let isBusy: Bool = {
            switch status {
            case .extracting, .translating: return true
            default: return false
            }
        }()
        let targetCode = store.translationSettings.targetLanguage
        let targetLabel = Self.localizedLanguageLabel(for: targetCode)
        let subtitle: String = {
            switch status {
            case .idle:
                return "オンデバイス翻訳"
            case .extracting:
                return "ページを解析中…"
            case .translating(let done, let total, _, _):
                return "翻訳中… (\(done)/\(total))"
            case .translated:
                return "\(targetLabel)に翻訳済み"
            case .failed:
                return "翻訳に失敗しました"
            }
        }()

        return extensionRow(
            icon: "translate",
            iconColor: .blue,
            iconTintActive: isTranslated,
            title: "ページ翻訳",
            subtitle: subtitle,
            detailHelp: "翻訳の詳細オプションを開く",
            onOpenDetail: {
                store.isSiteControlPresented = false
                DispatchQueue.main.async {
                    store.isTranslationPopoverPresented = true
                }
            }
        ) {
            HStack(spacing: 5) {
                PanelDropdownMenuButton(
                    store: store,
                    title: targetLabel,
                    options: Self.languageMenuOptions,
                    selection: Binding(
                        get: { store.translationSettings.targetLanguage },
                        set: { code in store.updateTranslationSettings { $0.targetLanguage = code } }
                    ),
                    helpText: "翻訳先の言語を選択"
                )

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 48, height: 26)
                } else if isTranslated {
                    Button("原文") {
                        store.restoreOriginalActiveTab()
                    }
                    .buttonStyle(PanelButtonStyle(compact: true))
                    .help("原文に戻す")
                } else {
                    Button("翻訳") {
                        store.requestPageTranslation()
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true, compact: true))
                    .disabled(store.activeURL == nil)
                    .help("このページを翻訳 (⌘⌥T)")
                }
            }
        }
    }
}

/// 行のどこを押しても詳細画面へ移る行。行内のボタンなどの操作はそちらを優先する。
private struct NavigationRow<Content: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(isHovered ? 0.05 : 0))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { isHovered = $0 }
            .help(help)
            .accessibilityAction(named: help, action)
    }
}
