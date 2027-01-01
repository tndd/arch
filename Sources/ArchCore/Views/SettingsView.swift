import SwiftUI

public struct SettingsView: View {
    @Bindable public var store: BrowserStore
    @State internal var selectedCategory: SettingsCategory = .appearance
    @State internal var hoveredCategory: SettingsCategory?
    @State internal var installedFonts: (curated: [String], others: [String]) = AppearanceSettings.installedFontFamilies()

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 0) {
            verticalSidebar

            Divider()

            detailPane
        }
        .frame(minWidth: 680, idealWidth: 780, maxWidth: .infinity, minHeight: 480, idealHeight: 620, maxHeight: .infinity)
    }

    // MARK: - Left Vertical Category Sidebar

    internal var verticalSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L10n.tr("Arch 設定"))
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(SettingsCategoryGroup.allCases) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 2)

                            ForEach(SettingsCategory.categories(in: group)) { category in
                                sidebarRow(for: category)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }

            Divider()
                .opacity(0.4)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Arch v\(UpdateCheckService.currentAppVersion)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.checkForUpdates(userInitiated: true)
                    } label: {
                        if store.isCheckingForUpdates {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text(L10n.tr("更新を確認"))
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.isCheckingForUpdates)
                }

                if case .updateAvailable(let release) = store.updateCheckResult {
                    Button(L10n.tr("v\(release.version) をダウンロード…")) {
                        store.openTab(url: release.dmgDownloadURL ?? release.htmlURL, activate: true)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 216)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    internal func sidebarRow(for category: SettingsCategory) -> some View {
        let isSelected = selectedCategory == category
        let isHovered = hoveredCategory == category

        return Button {
            selectedCategory = category
        } label: {
            HStack(spacing: 10) {
                Image(systemName: category.iconName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        category.badgeColor.gradient,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )

                Text(category.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredCategory = hovering ? category : (hoveredCategory == category ? nil : hoveredCategory)
        }
    }

    // MARK: - Right Detail Pane

    internal var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: selectedCategory.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(
                        selectedCategory.badgeColor.gradient,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedCategory.title)
                        .font(.system(size: 17, weight: .semibold))
                    Text(selectedCategory.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch selectedCategory {
                case .appearance:
                    appearanceTab
                case .translation:
                    translationTab
                case .power:
                    powerTab
                case .passwords:
                    BitwardenSettingsTabView(store: store)
                case .adBlock:
                    embeddedExtensionCard {
                        AdBlockPopoverView(store: store, embeddedInSettings: true)
                    }
                case .darkMode:
                    embeddedExtensionCard {
                        DarkModePopoverView(store: store, embeddedInSettings: true)
                    }
                case .experimental:
                    ExperimentalSettingsTabView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    internal func embeddedExtensionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content()
                    .padding(18)
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
            }
            .padding(20)
        }
    }

    // MARK: - Appearance Pane
}
