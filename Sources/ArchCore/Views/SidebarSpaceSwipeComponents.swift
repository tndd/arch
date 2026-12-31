import SwiftUI

extension SidebarView {
    /// サイドバー下部のスペースインジケーター（非選択ドット＋スライド移動する白い選択ピル）の幾何計算 (#143, #159)。
    public enum SpaceIndicatorLayout {
        public static let dotWidth: CGFloat = 6
        public static let pillWidth: CGFloat = 18
        public static let dotSlotWidth: CGFloat = 14
        public static let pillSlotWidth: CGFloat = 22
        public static let slotSpacing: CGFloat = 6
        public static let barHeight: CGFloat = 22

        public static func totalWidth(count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return pillSlotWidth + CGFloat(count - 1) * (dotSlotWidth + slotSpacing)
        }

        public static func slotWidth(at index: Int, activeIndex: Int) -> CGFloat {
            index == activeIndex ? pillSlotWidth : dotSlotWidth
        }

        public static func slotMinX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            let clampedActive = min(max(0, activeIndex), count - 1)
            let clampedIndex = min(max(0, index), count - 1)
            if clampedIndex <= clampedActive {
                return CGFloat(clampedIndex) * (dotSlotWidth + slotSpacing)
            }
            return pillSlotWidth + CGFloat(clampedIndex - 1) * dotSlotWidth + CGFloat(clampedIndex) * slotSpacing
        }

        public static func slotCenterX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            let clampedActive = min(max(0, activeIndex), max(0, count - 1))
            let clampedIndex = min(max(0, index), max(0, count - 1))
            return slotMinX(at: clampedIndex, activeIndex: clampedActive, count: count)
                + slotWidth(at: clampedIndex, activeIndex: clampedActive) / 2
        }

        public static func pillMinX(activeIndex: Int, count: Int) -> CGFloat {
            let clampedActive = min(max(0, activeIndex), max(0, count - 1))
            return slotCenterX(at: clampedActive, activeIndex: clampedActive, count: count) - pillWidth / 2
        }

        public static func dotMinX(at index: Int, activeIndex: Int, count: Int) -> CGFloat {
            slotCenterX(at: index, activeIndex: activeIndex, count: count) - dotWidth / 2
        }

        /// スワイプ進捗 (`-1...1`) を加味した連続アクティブインデックス（端では ±0.25 まで弾性許容、#159）。
        public static func continuousActiveIndex(activeIndex: Int, swipeProgress: CGFloat, count: Int) -> CGFloat {
            guard count > 1 else { return 0 }
            let raw = CGFloat(activeIndex) - swipeProgress
            return min(CGFloat(count - 1) + 0.25, max(-0.25, raw))
        }

        /// 連続インデックスに応じた選択ピルの X 座標（隣接スロット間を線形補間＋端ラバーバンド追従、#159）。
        public static func interpolatedPillMinX(continuousActiveIndex: CGFloat, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            if count == 1 { return pillMinX(activeIndex: 0, count: 1) }
            if continuousActiveIndex < 0 {
                return pillMinX(activeIndex: 0, count: count) + continuousActiveIndex * 10
            }
            let maxIdx = CGFloat(count - 1)
            if continuousActiveIndex > maxIdx {
                return pillMinX(activeIndex: count - 1, count: count) + (continuousActiveIndex - maxIdx) * 10
            }
            let lower = Int(floor(continuousActiveIndex))
            let upper = min(count - 1, lower + 1)
            let t = continuousActiveIndex - CGFloat(lower)
            let x0 = pillMinX(activeIndex: lower, count: count)
            let x1 = pillMinX(activeIndex: upper, count: count)
            return x0 + (x1 - x0) * t
        }

        /// 連続インデックスに応じた各非選択ドットの X 座標 (#159)。
        public static func interpolatedDotMinX(at index: Int, continuousActiveIndex: CGFloat, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            let clamped = min(CGFloat(count - 1), max(0, continuousActiveIndex))
            let lower = Int(floor(clamped))
            let upper = min(count - 1, lower + 1)
            let t = clamped - CGFloat(lower)
            let x0 = dotMinX(at: index, activeIndex: lower, count: count)
            let x1 = dotMinX(at: index, activeIndex: upper, count: count)
            return x0 + (x1 - x0) * t
        }

        /// 選択ピルが横切る際の非選択ドットの透明度（0.0〜1.0、#159）。
        public static func interpolatedDotOpacity(at index: Int, continuousActiveIndex: CGFloat) -> Double {
            let dist = abs(CGFloat(index) - continuousActiveIndex)
            return Double(min(1.0, max(0.0, dist)))
        }

        /// 選択ピルが横切る際の非選択ドットのスケール（0.65〜1.0、#159）。
        public static func interpolatedDotScale(at index: Int, continuousActiveIndex: CGFloat) -> CGFloat {
            let dist = min(1.0, abs(CGFloat(index) - continuousActiveIndex))
            return 0.65 + 0.35 * dist
        }
    }
}

/// スワイプ・スライド遷移中に隣接／退場スペースを軽量プレビュー描画するビュー (#159)。
internal struct SidebarSpacePreviewColumnView: View {
    let store: BrowserStore
    let space: Space
    let fontSize: CGFloat
    let rowIconSize: CGFloat
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SidebarSpaceHeaderRowView(
                store: store,
                spaceOverride: space,
                fontSize: fontSize,
                uiScale: uiScale,
                palette: palette
            )

            if !space.isPinnedSectionCollapsed {
                let topPinned = space.topLevelPinnedTabs
                let rootFolders = space.childFolders(of: nil)
                if !topPinned.isEmpty || !rootFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(topPinned) { tab in
                            previewTabRow(tab: tab, indent: 0)
                        }
                        ForEach(rootFolders) { folder in
                            previewFolderTree(folder: folder, depth: 0)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Rectangle()
                    .fill(palette.secondaryText.opacity(0.22))
                    .frame(height: 1)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 2)

            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(store.appearanceSettings.uiSymbolFont(size: max(11, fontSize * 0.85), role: .label))
                    .frame(width: rowIconSize, height: rowIconSize)
                Text(L10n.string("sidebar.newTab"))
                    .font(store.appearanceSettings.uiFont(size: fontSize, role: .body))
                Spacer()
            }
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 6 * uiScale)

            VStack(spacing: 4) {
                ForEach(space.todayTabs) { tab in
                    previewTabRow(tab: tab, indent: 0)
                }
            }
        }
        .foregroundStyle(palette.primaryText)
    }

    private func previewTabRow(tab: BrowserTab, indent: Int) -> some View {
        let isSelected = space.activeTabID == tab.id
        let host = URLResolver.host(for: tab.isPinned ? (tab.homeURL ?? tab.url) : tab.url)
        let iconURL = tab.isPinned ? (tab.pinnedFaviconURL ?? tab.faviconURL) : tab.faviconURL

        return HStack(spacing: 8) {
            FaviconView(
                host: host,
                iconURL: iconURL,
                fallbackText: tab.displayTitle,
                size: rowIconSize,
                isDarkBackground: palette.isDarkTheme
            )
            Text(tab.sidebarRowTitle())
                .font(store.appearanceSettings.uiFont(size: fontSize, role: isSelected ? .emphasis : .body))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(isSelected ? palette.primaryText : palette.primaryText.opacity(0.86))
            Spacer(minLength: 4)
        }
        .padding(.leading, CGFloat(8 + indent * 14))
        .padding(.trailing, 7)
        .padding(.vertical, 6 * uiScale)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? palette.activeSurfaceFill : .clear)
        )
    }

    private func previewFolderTree(folder: TabFolder, depth: Int) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: folder.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: max(8.5, fontSize - 4.5), weight: .semibold))
                        .foregroundStyle(folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme))
                        .frame(width: 10)
                    ArcFolderIconView(
                        isOpen: folder.isExpanded,
                        size: rowIconSize + 1
                    )
                    .foregroundStyle(folder.resolvedColor.accentColor(isDarkTheme: palette.isDarkTheme))
                    Text(folder.name)
                        .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                        .foregroundStyle(folder.resolvedColor.labelColor(isDarkTheme: palette.isDarkTheme))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.leading, CGFloat(8 + depth * 14))
                .padding(.vertical, 5 * uiScale)

                if folder.isExpanded {
                    ForEach(space.tabs(inFolder: folder.id)) { tab in
                        previewTabRow(tab: tab, indent: depth + 1)
                    }
                    ForEach(space.childFolders(of: folder.id)) { sub in
                        previewFolderTree(folder: sub, depth: depth + 1)
                    }
                }
            }
        )
    }
}

/// ライブラリドロワー開閉状態の観測を `SidebarView` 本体から分離するための小サブビュー (#157)。
internal struct SidebarLibraryDrawerButtonView: View {
    let store: BrowserStore
    let uiScale: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        Button {
            if store.isHistoryDrawerPresented {
                store.isHistoryDrawerPresented = false
            } else {
                store.toggleHistoryDrawer()
            }
        } label: {
            Image(systemName: "archivebox")
                .font(store.appearanceSettings.uiSymbolFont(size: 12.5 * uiScale, role: .emphasis))
                .foregroundStyle(store.isHistoryDrawerPresented ? palette.primaryText : palette.secondaryText)
                .frame(width: 24, height: 22)
                .background(
                    store.isHistoryDrawerPresented ? palette.activeSurfaceFill : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("sidebar.help.library"))
    }
}
