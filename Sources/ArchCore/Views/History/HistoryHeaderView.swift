import AppKit
import SwiftUI

extension HistoryTimelinePanelView {
    var headerSection: some View {
        let archivedCount = timeline.archivedCount
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 4) {
                tabButton(
                    title: L10n.tr("履歴"),
                    tab: .history,
                    showArchiveIcon: false,
                    badgeCount: 0
                )

                tabButton(
                    title: L10n.tr("アーカイブ"),
                    tab: .archive,
                    showArchiveIcon: archivedCount > 0,
                    badgeCount: archivedCount
                )

                Spacer(minLength: 8)

                Button {
                    withAnimation(reduceMotion ? nil : ArchMetrics.transition) { isOrganizeMode.toggle() }
                } label: {
                    Label(isOrganizeMode ? L10n.tr("完了") : L10n.tr("整理"), systemImage: isOrganizeMode ? "checkmark" : "checklist")
                }
                .buttonStyle(PanelButtonStyle(prominent: isOrganizeMode))
                .environment(\.colorScheme, .dark)
            }

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.48))

                    TextField(
                        activeTab == .history ? L10n.tr("履歴を検索") : L10n.tr("アーカイブを検索"),
                        text: $searchQuery
                    )
                    .textFieldStyle(.plain)
                    .font(store.appearanceSettings.uiFont(size: 13))
                    .focused($isSearchFocused)
                    .disabled(!store.isHistoryDrawerPresented)

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("検索をクリア"))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(surface.searchBackground, in: RoundedRectangle(cornerRadius: ArchMetrics.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ArchMetrics.controlRadius, style: .continuous)
                        .strokeBorder(isSearchFocused ? surface.accentColor.opacity(0.7) : Color.white.opacity(0.09), lineWidth: 1)
                )

                HistorySpaceFilterView(store: store, filter: $spaceFilter, counts: timeline.result.counts,
                                       hasDeleted: timeline.index?.hasDeleted == true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func tabButton(
        title: String,
        tab: HistoryPanelSubTab,
        showArchiveIcon: Bool,
        badgeCount: Int
    ) -> some View {
        let isSelected = activeTab == tab
        let indicatorColor = (tab == .archive) ? HistoryTimelineStyle.archiveOrange : surface.accentColor

        return Button {
            withAnimation(reduceMotion ? nil : ArchMetrics.transition) {
                activeTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                if showArchiveIcon {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HistoryTimelineStyle.archiveOrange)
                        .scaleEffect(archivePulse ? 1.24 : 1.0)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.50))

                if showArchiveIcon && badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? .white : HistoryTimelineStyle.archiveOrange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            HistoryTimelineStyle.archiveOrange.opacity(isSelected ? 0.36 : 0.18),
                            in: Capsule()
                        )
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.65), value: showArchiveIcon)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.52), value: archivePulse)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if isSelected { ArchSelectionPill(namespace: selectionPill, tint: indicatorColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
