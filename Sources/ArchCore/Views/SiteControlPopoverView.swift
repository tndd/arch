import SwiftUI

public struct SiteControlPopoverView: View {
    @Bindable public var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme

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

    private var isDarkModeActive: Bool {
        effectiveDarkConfig.isActive(systemIsDark: store.isSystemDarkMode)
    }

    private var darkModeStatusSubtitle: String {
        switch effectiveDarkConfig.activation {
        case .off:
            return "Off"
        case .auto:
            return store.isSystemDarkMode ? "Auto • Active (System Dark)" : "Auto • Paused (System Light)"
        case .on:
            return "Always On"
        }
    }

    private var blockedOnPage: Int {
        guard let tab = store.activeTab else { return 0 }
        return store.runtimeState(for: tab.id)?.blockedCount ?? 0
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Icon + Label Segmented Tab Bar
            HStack(spacing: 3) {
                ForEach(SiteControlTab.allCases) { tab in
                    let isSelected = store.siteControlActiveTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            store.siteControlActiveTab = tab
                        }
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
                        .padding(.vertical, 5.5)
                        .padding(.horizontal, 4)
                        .background(
                            isSelected ? Color.primary.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 8)

            Divider()

            switch store.siteControlActiveTab {
            case .overview:
                overviewContent
            case .passwords:
                BitwardenPopoverView(store: store, embeddedInControlCenter: true)
            case .adBlock:
                AdBlockPopoverView(store: store)
            case .darkMode:
                DarkModePopoverView(store: store)
            }
        }
        .foregroundStyle(.primary)
        .frame(width: 392)
    }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Site Header with compact Copy URL / Open in Safari icon actions on the trailing edge
            HStack(spacing: 10) {
                FaviconView(
                    host: activeHost,
                    iconURL: store.activeTab?.faviconURL,
                    fallbackText: store.activeTab?.displayTitle ?? "A",
                    size: 20,
                    isDarkBackground: colorScheme == .dark
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text(activeHost ?? "No Active Site")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(store.activeURLString.hasPrefix("https://") ? "Secure connection (HTTPS)" : (store.activeURLString.isEmpty ? "Open a webpage" : "Standard connection"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Button {
                        store.copyCurrentURL()
                    } label: {
                        Image(systemName: "link")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .controlSize(.small)
                    .disabled(store.activeURLString.isEmpty)
                    .help("Copy URL (⌘⇧C)")

                    Button {
                        store.openCurrentInSafari()
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .controlSize(.small)
                    .disabled(store.activeURL == nil)
                    .help("Open in Safari (⌘⇧O)")
                }
            }

            // Page Zoom Quick Control
            HStack(spacing: 8) {
                Text("Page Zoom")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.zoomOutActiveTab()
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(PanelButtonStyle())
                .controlSize(.mini)
                .help("Zoom Out (⌘-)")

                Button("\(Int((store.activePageZoom * 100).rounded()))%") {
                    store.resetZoomActiveTab()
                }
                .font(.caption.monospacedDigit())
                .buttonStyle(PanelButtonStyle())
                .frame(minWidth: 42)
                .help("Reset Zoom (⌘0)")

                Button {
                    store.zoomInActiveTab()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(PanelButtonStyle())
                .controlSize(.mini)
                .help("Zoom In (⌘+)")
            }

            Divider()

            Text("EXTENSIONS")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)

            // Ad Blocker Extension Row
            HStack(spacing: 10) {
                Image(systemName: isAdBlockActive ? "shield.lefthalf.filled" : "shield.slash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isAdBlockActive ? .green : .secondary)
                    .frame(width: 26, height: 26)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Arch Ad Blocker")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(isAdBlockActive ? "Active • \(blockedOnPage) blocked on page" : "Paused on this site")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { isAdBlockActive },
                    set: { _ in store.toggleAdBlockForCurrentSite() }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

                Button {
                    store.siteControlActiveTab = .adBlock
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Configure Ad Blocker")
            }

            // Forced Dark Mode Extension Row
            HStack(spacing: 10) {
                Image(systemName: effectiveDarkConfig.activation == .auto ? "circle.lefthalf.filled" : (isDarkModeActive ? "moon.fill" : "moon"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isDarkModeActive ? .yellow : .secondary)
                    .frame(width: 26, height: 26)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Forced Dark Mode")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(darkModeStatusSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Picker("", selection: Binding(
                    get: { effectiveDarkConfig.activation },
                    set: { mode in
                        store.setDarkModeActivationForCurrentContext(mode)
                    }
                )) {
                    ForEach(DarkModeActivation.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 124)

                Button {
                    store.siteControlActiveTab = .darkMode
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Adjust Dark Mode sliders")
            }

            // Bitwarden Passwords & Passkeys Row
            if store.bitwardenSettings.isEnabled {
                bitwardenControlRow
            }

            // Local On-Device Page Translation Row
            translationControlRow
        }
        .padding(14)
    }

    private var bitwardenControlRow: some View {
        let matchedCount = store.matchingBitwardenItemsForActiveSite.count

        return HStack(spacing: 10) {
            Image(systemName: store.isBitwardenUnlocked ? "key.fill" : "key")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(store.isBitwardenUnlocked ? Color.accentColor : .secondary)
                .frame(width: 26, height: 26)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 1) {
                Text("Bitwarden Vault")
                    .font(.system(size: 12.5, weight: .medium))
                Text(
                    store.isBitwardenUnlocked
                        ? (matchedCount > 0 ? "\(matchedCount) login\(matchedCount == 1 ? "" : "s") for this site" : "Unlocked • \(store.bitwardenItems.count) items")
                        : (store.hasStoredBitwardenKeychainSession ? "Locked • Touch ID ready" : "Locked")
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if !store.isBitwardenUnlocked && store.hasStoredBitwardenKeychainSession {
                Button {
                    Task {
                        await store.unlockBitwardenWithTouchID(reopenSiteControlOnPasswords: true)
                    }
                } label: {
                    Label("Touch ID", systemImage: "touchid")
                        .font(.caption)
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .controlSize(.mini)
                .disabled(store.isBitwardenBusy)
            }

            Button {
                store.siteControlActiveTab = .passwords
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Open Passwords & Passkeys")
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

        return HStack(spacing: 10) {
            Image(systemName: "translate")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isTranslated ? .blue : .secondary)
                .frame(width: 26, height: 26)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 1) {
                Text("Local Translate")
                    .font(.system(size: 12.5, weight: .medium))
                Picker("", selection: Binding(
                    get: { store.translationSettings.targetLanguage },
                    set: { code in store.updateTranslationSettings { $0.targetLanguage = code } }
                )) {
                    ForEach(TranslationLanguageOption.supportedTargets) { lang in
                        Text(lang.displayName).tag(lang.code)
                    }
                }
                .labelsHidden()
                .controlSize(.mini)
                .frame(maxWidth: 140, alignment: .leading)
            }

            Spacer()

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else if isTranslated {
                Button("Original") {
                    store.restoreOriginalActiveTab()
                }
                .buttonStyle(PanelButtonStyle())
                .controlSize(.small)
            } else {
                Button("Translate") {
                    store.requestPageTranslation()
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .controlSize(.small)
                .disabled(store.activeURL == nil)
            }
        }
    }
}
