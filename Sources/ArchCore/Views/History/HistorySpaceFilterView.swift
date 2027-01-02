import SwiftUI

struct HistorySpaceFilterView: View {
    let store: BrowserStore
    @Binding var filter: HistorySpaceFilter
    let counts: [HistorySpaceFilter: Int]
    let hasDeleted: Bool

    private var selection: (String, Color?) {
        switch filter {
        case .all: return (L10n.tr("すべてのスペース"), nil)
        case .deletedSpaces: return (L10n.tr("削除済み"), HistorySpaceBadge.deletedGray.color)
        case .space(let id):
            guard let space = store.spaceOutlines.first(where: { $0.id == id }) else { return (L10n.tr("すべてのスペース"), nil) }
            return (space.name, HistorySpaceBadge.vividAccent(for: space).color)
        }
    }

    private func entries() -> [ThemedContextMenuEntry] {
        func option(_ key: HistorySpaceFilter, _ name: String, color: Color? = nil) -> ThemedContextMenuEntry {
            .item(name, systemImage: key == .all ? "square.grid.2x2" : nil, swatchColor: color,
                  isChecked: filter == key, shortcutHint: counts[key, default: 0].formatted()) {
                filter = key
            }
        }
        var items = [option(.all, L10n.tr("すべてのスペース"))]
        for archived in [false, true] {
            let spaces = store.spaceOutlines.filter { $0.isArchived == archived }
            guard !spaces.isEmpty else { continue }
            items.append(.divider)
            for space in spaces {
                items.append(option(.space(space.id), space.name + (archived ? L10n.tr("（アーカイブ済み）") : ""),
                                    color: HistorySpaceBadge.vividAccent(for: space).color))
            }
        }
        if hasDeleted {
            items += [.divider, option(.deletedSpaces, L10n.tr("削除済みスペース"), color: HistorySpaceBadge.deletedGray.color)]
        }
        return items
    }

    var body: some View {
        let (name, accent) = selection
        let shape = RoundedRectangle(cornerRadius: ArchMetrics.controlRadius, style: .continuous)
        HStack(spacing: 0) {
            ArchMenu(store: store, entries: entries) { _ in
                HStack(spacing: 7) {
                    if let accent {
                        Circle().fill(accent).frame(width: 8, height: 8)
                    } else {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11))
                    }
                    Text(name)
                        .font(store.appearanceSettings.uiFont(size: 12, role: .label))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
            }
            .accessibilityLabel(L10n.tr("スペースで絞り込み"))
            .accessibilityValue(name)
            .help(name)
            if accent != nil {
                Button { filter = .all } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 26, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("スペースの絞り込みを解除"))
            }
        }
        .frame(width: 168)
        .foregroundStyle(Color.drawerInk.opacity(0.9))
        .background((accent ?? Color.drawerInk).opacity(accent == nil ? 0.07 : 0.16), in: shape)
        .overlay(shape.strokeBorder((accent ?? Color.drawerInk).opacity(accent == nil ? 0.12 : 0.52), lineWidth: 0.75))
    }
}
