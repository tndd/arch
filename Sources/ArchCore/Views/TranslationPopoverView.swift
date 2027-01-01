import SwiftUI

public struct TranslationPopoverView: View {
    @Bindable public var store: BrowserStore
    @State private var selectedSource: String = "en"
    @State private var selectedTarget: String = "ja"
    @State private var isCancelHovered: Bool = false
    @State private var isPrimaryHovered: Bool = false

    public init(store: BrowserStore) {
        self.store = store
    }

    private var activeHost: String? {
        store.activeHost
    }

    private var status: PageTranslationStatus {
        store.translator.activeStatus
    }

    private var isTranslated: Bool {
        if case .translated = status { return true }
        return false
    }

    private var isBusy: Bool {
        switch status {
        case .extracting, .translating: return true
        default: return false
        }
    }

    private var headerTitle: String {
        switch status {
        case .idle:
            return L10n.tr("このページを翻訳しますか？")
        case .extracting:
            return L10n.tr("ページを解析中…")
        case .translating(let completed, let total, _, _):
            return L10n.tr("翻訳中… (\(completed)/\(total))")
        case .translated:
            return L10n.tr("このページは翻訳済みです")
        case .failed:
            return L10n.tr("翻訳できませんでした")
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header row + modern gear menu
            HStack(spacing: 10) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(headerTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.96))
                Spacer()
                settingsGearMenu
            }

            if case .failed(let message) = status {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.45))
                    .lineLimit(2)
            }

            // Modern full-width language selector fields matching reference screenshot
            VStack(alignment: .leading, spacing: 14) {
                modernLanguageDropdown(label: L10n.tr("翻訳元"), selection: $selectedSource)
                modernLanguageDropdown(label: L10n.tr("翻訳先"), selection: $selectedTarget)
            }

            // Bottom right-aligned modern rounded action buttons
            HStack(spacing: 10) {
                Spacer()

                if isTranslated {
                    Button {
                        store.translator.restoreActiveTab()
                        store.translator.isPopoverPresented = false
                    } label: {
                        Text(L10n.tr("原文に戻す"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 18)
                            .frame(height: 36)
                            .background(
                                Color.white.opacity(isCancelHovered ? 0.16 : 0.10),
                                in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isCancelHovered = $0 }

                    Button {
                        store.translator.updateSettings { $0.targetLanguage = selectedTarget }
                        store.translator.translatePage(
                            sourceLanguageCode: selectedSource,
                            targetLanguageCode: selectedTarget
                        )
                        store.translator.isPopoverPresented = false
                    } label: {
                        Text(L10n.tr("再翻訳"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color(.sRGB, red: 0.08, green: 0.10, blue: 0.14, opacity: 1.0))
                            .padding(.horizontal, 20)
                            .frame(height: 36)
                            .background(
                                Color(.sRGB, red: 0.56, green: 0.65, blue: 0.76, opacity: isPrimaryHovered ? 1.0 : 0.92),
                                in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .onHover { isPrimaryHovered = $0 }
                } else {
                    Button {
                        store.translator.dismissPrompt()
                    } label: {
                        Text(L10n.tr("キャンセル"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 18)
                            .frame(height: 36)
                            .background(
                                Color.white.opacity(isCancelHovered ? 0.16 : 0.10),
                                in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isCancelHovered = $0 }

                    let canTranslate = !isBusy && selectedSource.lowercased() != selectedTarget.lowercased()
                    Button {
                        store.translator.updateSettings { $0.targetLanguage = selectedTarget }
                        store.translator.translatePage(
                            sourceLanguageCode: selectedSource,
                            targetLanguageCode: selectedTarget
                        )
                        store.translator.isPopoverPresented = false
                    } label: {
                        Text(L10n.tr("翻訳"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color(.sRGB, red: 0.08, green: 0.10, blue: 0.14, opacity: 1.0))
                            .padding(.horizontal, 22)
                            .frame(height: 36)
                            .background(
                                Color(.sRGB, red: 0.56, green: 0.65, blue: 0.76, opacity: isPrimaryHovered ? 1.0 : 0.92),
                                in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
                            )
                            .opacity(canTranslate ? 1.0 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canTranslate)
                    .onHover { isPrimaryHovered = $0 }
                }
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 390)
        .background(ArchGlassSurface(theme: .from(store: store), panel: true))
        .background(
            LinearGradient(
                colors: [
                    Color(.sRGB, red: 0.14, green: 0.15, blue: 0.19, opacity: 0.98),
                    Color(.sRGB, red: 0.17, green: 0.19, blue: 0.25, opacity: 0.98)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .environment(\.colorScheme, .dark)
        .onAppear {
            syncInitialLanguages()
        }
    }

    private func modernLanguageDropdown(label: String, selection: Binding<String>) -> some View {
        LanguageDropdownRow(
            store: store,
            label: label,
            currentName: displayLabel(for: selection.wrappedValue),
            selection: selection,
            displayLabel: displayLabel
        )
    }

    private func displayLabel(for code: String) -> String {
        switch code {
        case "ja": return L10n.tr("日本語")
        case "en": return L10n.tr("英語")
        case "zh-Hans": return L10n.tr("中国語（簡体字）")
        case "zh-Hant": return L10n.tr("中国語（繁体字）")
        case "ko": return L10n.tr("韓国語")
        case "fr": return L10n.tr("フランス語")
        case "de": return L10n.tr("ドイツ語")
        case "es": return L10n.tr("スペイン語")
        case "it": return L10n.tr("イタリア語")
        case "pt": return L10n.tr("ポルトガル語")
        default:
            return PageTranslationEngine.languageDisplayName(for: code)
        }
    }

    private var settingsGearMenu: some View {
        let currentRule = store.translator.settings.rule(forHost: activeHost)

        return ArchMenu(store: store, entries: {
            var items: [ThemedContextMenuEntry] = []
            if let host = activeHost {
                items += [
                    .heading(L10n.tr("\(host) の設定")),
                    .item(L10n.tr("常に翻訳する"), isChecked: currentRule == .alwaysTranslate) {
                        store.translator.setRule(.alwaysTranslate, forHost: host)
                    },
                    .item(L10n.tr("このサイトは翻訳しない"), isChecked: currentRule == .neverTranslate) {
                        store.translator.setRule(.neverTranslate, forHost: host)
                    }
                ]
                if currentRule != .inheritDefault {
                    items.append(.item(L10n.tr("デフォルト設定に戻す"), systemImage: "arrow.uturn.backward") {
                        store.translator.setRule(.inheritDefault, forHost: host)
                    })
                }
                items.append(.divider)
            }
            items.append(.heading(L10n.tr("全体の動作モード")))
            for mode in TranslationBehavior.allCases {
                items.append(.item(mode.label, isChecked: store.translator.settings.behavior == mode) {
                    store.translator.updateSettings { $0.behavior = mode }
                    store.showToast(L10n.tr("翻訳モードを「\(mode.label)」に変更しました"))
                })
            }
            return items
        }) { _ in
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .help(L10n.tr("翻訳設定"))
    }

    private func syncInitialLanguages() {
        let target = store.translator.settings.targetLanguage
        selectedTarget = TranslationLanguageOption.supportedTargets.contains(where: { $0.code == target }) ? target : "ja"

        if let detected = store.translator.activeDetectedLanguage,
           let match = TranslationLanguageOption.supportedTargets.first(where: { $0.code.lowercased() == detected.lowercased() }) {
            selectedSource = match.code
        } else {
            selectedSource = (selectedTarget == "en") ? "ja" : "en"
        }
    }
}

private struct LanguageDropdownRow: View {
    let store: BrowserStore
    let label: String
    let currentName: String
    @Binding var selection: String
    let displayLabel: (String) -> String

    @State private var isHovered: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))

            ArchMenu(store: store, entries: {
                ThemedContextMenuEntry.choices(
                    TranslationLanguageOption.supportedTargets.map { ($0.code, displayLabel($0.code)) },
                    selection: $selection
                )
            }) { _ in
                HStack {
                    Text(currentName).font(store.appearanceSettings.uiFont(size: 13, role: .label)).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .foregroundStyle(.white)
            }
            .accessibilityLabel(label)
            .accessibilityValue(currentName)
            .background(
                Color.white.opacity(isHovered ? 0.13 : 0.085),
                in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ArchMetrics.controlRadius)
                    .stroke(
                        Color.white.opacity(isHovered ? 0.34 : 0.20),
                        lineWidth: 1
                    )
            )
            .onHover { isHovered = $0 }
        }
    }
}
