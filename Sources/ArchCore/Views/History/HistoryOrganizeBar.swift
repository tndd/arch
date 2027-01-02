import AppKit
import SwiftUI

extension HistoryTimelinePanelView {
    private var actionTargets: Set<UUID> {
        timeline.targets(selectedIDs, query: searchQuery, filter: spaceFilter)
    }

    // MARK: - Empty State & Organize Footer

    var emptyStateView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: activeTab == .history ? "clock.arrow.circlepath" : "archivebox")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(
                    activeTab == .archive
                        ? HistoryTimelineStyle.archiveOrange.opacity(0.45)
                        : Color.drawerInk.opacity(0.30)
                )
            Text(emptyMessage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.drawerInk.opacity(0.58))
            if activeTab == .archive && searchQuery.isEmpty && spaceFilter == .all {
                Text(L10n.tr("履歴の各行にあるアーカイブボタンを押すとマークが付き、ここに一覧表示されます。"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.drawerInk.opacity(0.40))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if !searchQuery.isEmpty || spaceFilter != .all {
            return activeTab == .history ? L10n.tr("一致する履歴がありません") : L10n.tr("一致するアーカイブがありません")
        }
        return activeTab == .history ? L10n.tr("履歴はまだありません") : L10n.tr("アーカイブはまだありません")
    }

    var organizeFooterBar: some View {
        HStack(spacing: 8) {
            Text(L10n.tr("\(selectedIDs.count)件を選択中"))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.drawerInk.opacity(0.80))

            Spacer(minLength: 6)

            if activeTab == .history {
                Button(L10n.tr("履歴をすべて消去")) {
                    store.history.clear(includeArchived: false)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(!searchQuery.isEmpty || spaceFilter != .all)
                .help(L10n.tr("絞り込みを解除すると使用できます"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.drawerInk.opacity(0.72))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button(L10n.tr("アーカイブ")) {
                    let targets = actionTargets
                    store.history.archive(targets)
                    triggerArchivePulse()
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.drawerInk.opacity(selectedIDs.isEmpty ? 0.35 : 0.96))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    HistoryTimelineStyle.archiveOrange.opacity(selectedIDs.isEmpty ? 0.18 : 0.80),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

                Button(L10n.tr("削除")) {
                    store.history.delete(actionTargets)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.drawerInk.opacity(selectedIDs.isEmpty ? 0.35 : 0.95))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color.red.opacity(selectedIDs.isEmpty ? 0.20 : 0.76),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            } else {
                Button(L10n.tr("すべて解除")) {
                    store.history.unarchive(Set(store.history.archivedEntries.map(\.id)))
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(!searchQuery.isEmpty || spaceFilter != .all)
                .help(L10n.tr("絞り込みを解除すると使用できます"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.drawerInk.opacity(0.72))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button(L10n.tr("マーク解除")) {
                    store.history.unarchive(actionTargets)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.drawerInk.opacity(selectedIDs.isEmpty ? 0.35 : 0.96))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    HistoryTimelineStyle.archiveOrange.opacity(selectedIDs.isEmpty ? 0.18 : 0.80),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

                Button(L10n.tr("完全削除")) {
                    store.history.delete(actionTargets)
                    selectedIDs.removeAll()
                    isOrganizeMode = false
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.drawerInk.opacity(selectedIDs.isEmpty ? 0.35 : 0.95))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color.red.opacity(selectedIDs.isEmpty ? 0.20 : 0.76),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.drawerWell.opacity(0.42))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.drawerInk.opacity(0.10))
                .frame(height: 0.75)
        }
    }

}
