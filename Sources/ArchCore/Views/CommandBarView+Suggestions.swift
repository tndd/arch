import AppKit
import SwiftUI

extension CommandBarView {
    internal func buildSuggestions() -> [CommandSuggestion] {
        if modeState == .picker {
            let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return CommandBarSpecialMode.pickerModes.filter { $0.matches(filter: filter) }.map { .selectMode(mode: $0) }
        }
        let plan = CommandBarSuggestionPlanner.plan(
            rawQuery: query,
            remoteSuggestions: remoteSuggestions,
            activeMode: targetFolderID == nil ? activeMode : nil,
            maxSuggestions: Self.maxVisibleSearchSuggestions
        )

        switch plan {
        case .actions(let filter):
            return matchingActions(filter)

        case .modePicker(let filter):
            let modes = CommandBarSpecialMode.pickerModes.filter { $0.matches(filter: filter) }
            return modes.map { .selectMode(mode: $0) }

        case .historyMode(let historyQuery):
            return historySuggestions(for: historyQuery, tab: .history)

        case .specialMode(let mode, let modeQuery):
            switch mode {
            case .history:
                return historySuggestions(for: modeQuery, tab: .history)
            case .archive:
                return historySuggestions(for: modeQuery, tab: .archive)
            case .stock:
                return tabModeSuggestions(for: modeQuery, stockOnly: true)
            case .tabs:
                return tabModeSuggestions(for: modeQuery, stockOnly: false)
            case .actions:
                return matchingActions(modeQuery.lowercased())
            case .calc:
                if let value = QuickCalculator.evaluate(modeQuery) {
                    return [.calculation(
                        expression: modeQuery,
                        formatted: QuickCalculator.format(value),
                        copyValue: QuickCalculator.rawCopyString(value)
                    )]
                }
                return []
            }

        case .recentTabs:
            guard targetFolderID == nil else { return [] }
            var items: [CommandSuggestion] = []
            var seenIDs = Set<UUID>()
            let activeSpace = store.activeSpace
            let activeCombined = (store.sharedFavorites + activeSpace.tabs)
                .filter { store.commandBarMode != .splitView || $0.id != store.activeTab?.id }
                .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            for tab in activeCombined where seenIDs.insert(tab.id).inserted {
                let folderName = tab.folderID.flatMap { id in
                    activeSpace.folders.first(where: { $0.id == id })?.name
                }
                items.append(.switchTab(space: activeSpace, tab: tab, folderName: folderName))
                if items.count >= Self.maxVisibleTabs {
                    return items
                }
            }
            for space in store.activeSpaces where space.id != activeSpace.id {
                let tabs = space.tabs.sorted { $0.lastAccessedAt > $1.lastAccessedAt }
                for tab in tabs where seenIDs.insert(tab.id).inserted {
                    let folderName = tab.folderID.flatMap { id in
                        space.folders.first(where: { $0.id == id })?.name
                    }
                    items.append(.switchTab(space: space, tab: tab, folderName: folderName))
                    if items.count >= Self.maxVisibleTabs {
                        return items
                    }
                }
            }
            return items

        case .url(let input, let displayURL):
            var items: [CommandSuggestion] = [.openURL(input: input, displayURL: displayURL)]
            if targetFolderID == nil {
                let local = matchedLocalSuggestions(for: query, maxTabs: 2, maxHistory: 2)
                items.append(contentsOf: local)
            }
            return items

        case .search(let primaryQuery, let extraSuggestions):
            var items: [CommandSuggestion] = [.searchWeb(query: primaryQuery)]
            if targetFolderID == nil {
                items.append(contentsOf: matchedLocalSuggestions(for: primaryQuery, maxTabs: 3, maxHistory: 2))
            }
            let remainingSlots = max(0, 7 - items.count)
            for suggestion in extraSuggestions.prefix(remainingSlots) {
                items.append(.searchWeb(query: suggestion))
            }
            return items
        }
    }

    internal func collectCrossSpaceTabCandidates() -> (candidates: [CommandBarTabCandidate], lookup: [UUID: (Space, BrowserTab, String?)]) {
        let activeSpace = store.activeSpace
        var candidates: [CommandBarTabCandidate] = []
        var lookup: [UUID: (Space, BrowserTab, String?)] = [:]

        for fav in store.sharedFavorites {
            let rt = store.runtimeState(for: fav.id)
            candidates.append(CommandBarTabCandidate(
                tabID: fav.id,
                spaceID: activeSpace.id,
                spaceName: activeSpace.name,
                title: rt?.title ?? fav.title,
                customTitle: fav.customTitle,
                urlString: rt?.url?.absoluteString ?? fav.urlString,
                isFavorite: true,
                isPinned: false,
                folderName: nil,
                lastAccessedAt: fav.lastAccessedAt
            ))
            lookup[fav.id] = (activeSpace, fav, nil)
        }
        for space in store.activeSpaces {
            let foldersByID = Dictionary(uniqueKeysWithValues: space.folders.map { ($0.id, $0.name) })
            for tab in space.tabs {
                let rt = store.runtimeState(for: tab.id)
                let folderName = tab.folderID.flatMap { foldersByID[$0] }
                candidates.append(CommandBarTabCandidate(
                    tabID: tab.id,
                    spaceID: space.id,
                    spaceName: space.name,
                    title: rt?.title ?? tab.title,
                    customTitle: tab.customTitle,
                    urlString: rt?.url?.absoluteString ?? tab.urlString,
                    isFavorite: false,
                    isPinned: tab.isPinned,
                    folderName: folderName,
                    lastAccessedAt: tab.lastAccessedAt
                ))
                lookup[tab.id] = (space, tab, folderName)
            }
        }
        return (candidates, lookup)
    }

    internal func tabModeSuggestions(for rawQuery: String, stockOnly: Bool) -> [CommandSuggestion] {
        let (candidates, lookup) = collectCrossSpaceTabCandidates()
        let hits = CommandBarSuggestionPlanner.filterTabsForMode(
            rawQuery: rawQuery,
            candidates: candidates,
            stockOnly: stockOnly,
            limit: Self.maxVisibleModeResults
        )
        return hits.compactMap { hit in
            guard let entry = lookup[hit.tabID] else { return nil }
            return .switchTab(space: entry.0, tab: entry.1, folderName: entry.2)
        }
    }

    /// `BrowserStore` のメモ化済み `HistoryTimelineBuilder.Index` を共用し、
    /// 2,000 件の履歴でも毎回 lowercased / バッジ解決を走らせず高速検索する (#157, #158)。
    internal func historySuggestions(for rawQuery: String, tab: HistoryPanelSubTab) -> [CommandSuggestion] {
        let cached = store.history.cachedTimeline(for: tab)
        let items = cached.index.items
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenURLKeys = Set<String>()
        var results: [CommandSuggestion] = []

        if trimmed.isEmpty {
            results.reserveCapacity(Self.maxVisibleModeResults)
            for item in items {
                let key = CommandBarSuggestionPlanner.normalizedURLKey(item.entry.urlString)
                guard !key.isEmpty, seenURLKeys.insert(key).inserted else { continue }
                results.append(.openHistory(entry: item.entry, spaceBadge: item.badge.name.isEmpty ? nil : item.badge))
                if results.count >= Self.maxVisibleModeResults { break }
            }
            return results
        }

        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(item: HistoryTimelineBuilder.PreparedEntry, score: Int)] = []
        for item in items {
            var totalScore = 0
            var matchedAll = true
            for token in tokens {
                var tokenBest = 0
                if item.searchTitle == token {
                    tokenBest = max(tokenBest, 120)
                } else if item.searchTitle.hasPrefix(token) {
                    tokenBest = max(tokenBest, 96)
                } else if item.searchTitle.contains(token) {
                    tokenBest = max(tokenBest, 72)
                }
                if item.lowercasedDomain.hasPrefix(token) {
                    tokenBest = max(tokenBest, 84)
                } else if item.searchURL.contains(token) {
                    tokenBest = max(tokenBest, 54)
                }
                if !item.searchSpace.isEmpty && item.searchSpace.contains(token) {
                    tokenBest = max(tokenBest, 42)
                }
                if tokenBest == 0 {
                    matchedAll = false
                    break
                }
                totalScore += tokenBest
            }
            if matchedAll {
                scored.append((item, totalScore))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.entry.visitedAt > rhs.item.entry.visitedAt
        }

        let maxItems = (tab == .history) ? max(1, Self.maxVisibleModeResults - 1) : Self.maxVisibleModeResults
        for hit in scored {
            let key = CommandBarSuggestionPlanner.normalizedURLKey(hit.item.entry.urlString)
            guard !key.isEmpty, seenURLKeys.insert(key).inserted else { continue }
            results.append(.openHistory(entry: hit.item.entry, spaceBadge: hit.item.badge.name.isEmpty ? nil : hit.item.badge))
            if results.count >= maxItems { break }
        }

        // 履歴モードで検索語があるときはフル履歴ドロワーへ検索語を引き継げる導線を末尾に用意 (#158)
        if tab == .history {
            results.append(
                .action(
                    id: "open-full-history:\(trimmed)",
                    title: L10n.tr("履歴ドロワーで「\(trimmed)」をすべて表示 (⌘↩)"),
                    icon: "clock.arrow.circlepath"
                ) {
                    store.openHistoryDrawer(initialQuery: trimmed)
                }
            )
        }
        return results
    }

    internal func matchedLocalSuggestions(for rawQuery: String, maxTabs: Int, maxHistory: Int) -> [CommandSuggestion] {
        let (openTabCandidates, tabLookup) = collectCrossSpaceTabCandidates()

        var historyLookup: [UUID: HistoryEntry] = [:]
        let historyCandidates: [CommandBarHistoryCandidate] = store.history.entries.prefix(300).map { entry in
            historyLookup[entry.id] = entry
            return CommandBarHistoryCandidate(
                id: entry.id,
                title: entry.title,
                customTitle: entry.customTitle,
                urlString: entry.urlString,
                visitedAt: entry.visitedAt
            )
        }

        let matches = CommandBarSuggestionPlanner.matchLocalCandidates(
            rawQuery: rawQuery,
            openTabs: openTabCandidates,
            history: historyCandidates,
            maxTabs: maxTabs,
            maxHistory: maxHistory
        )

        var result: [CommandSuggestion] = []
        for tabMatch in matches.tabs {
            if let pair = tabLookup[tabMatch.tabID] {
                result.append(.switchTab(space: pair.0, tab: pair.1, folderName: pair.2))
            }
        }
        for histMatch in matches.history {
            if let entry = historyLookup[histMatch.id] {
                result.append(.openHistory(entry: entry, spaceBadge: nil))
            }
        }
        return result
    }

    internal func matchingActions(_ filter: String) -> [CommandSuggestion] {
        let actions = builtInActions()
        let matched = filter.isEmpty ? actions : actions.filter { item in
            guard case .action(_, let title, let keywords, _, _) = item else { return false }
            return title.lowercased().contains(filter) || keywords.lowercased().contains(filter)
        }
        return Array(matched.prefix(Self.maxVisibleModeResults))
    }

    internal func builtInActions() -> [CommandSuggestion] {
        [
            .action(id: "pin-tab", title: L10n.tr("タブをストックに追加 / 解除 (⌘D)"), keywords: "Add / Remove Active Tab from Stock (⌘D)", icon: ArchSymbol.stock.rawValue) {
                store.togglePinActiveTab()
            },
            .action(id: "new-folder", title: L10n.tr("新規フォルダ (⌘⇧F)"), keywords: "New Folder (⌘⇧F)", icon: "folder.badge.plus") {
                store.beginNewFolderInline(parentFolderID: nil)
            },
            .action(id: "reopen-closed-tab", title: L10n.tr("閉じたタブを復元 (⌘⇧T)"), keywords: "Reopen Closed Tab (⌘⇧T)", icon: "arrow.uturn.backward.circle") {
                _ = store.reopenLastClosedTab()
            },
            .action(id: "reload-page", title: L10n.tr("ページを再読み込み (⌘R)"), keywords: "Reload Page (⌘R)", icon: "arrow.clockwise") {
                store.reloadActiveTab()
            },
            .action(id: "print-page", title: L10n.tr("印刷 / PDF に書き出し (⌘P)"), keywords: "Print / Export PDF (⌘P)", icon: "printer") {
                store.printActiveTab()
            },
            .action(id: "translate-page", title: L10n.tr("ページを翻訳 (⌘⌥T)"), keywords: "Translate Page On-Device (⌘⌥T)", icon: "translate") {
                store.translator.toggleActiveTab()
            },
            .action(id: "toggle-dark", title: L10n.tr("ページの配色を切り替え (⌘⇧D)"), keywords: "Switch Page Colors (⌘⇧D)", icon: "circle.lefthalf.filled") {
                store.toggleDarkModeQuick()
            },
            .action(id: "toggle-adblock", title: L10n.tr("このサイトの広告ブロックを切り替え (⌘⇧B)"), keywords: "Toggle Ad Blocker for Site (⌘⇧B)", icon: "shield.lefthalf.filled") {
                store.toggleAdBlockForCurrentSite()
            },
            .action(id: "toggle-history", title: L10n.tr("履歴を表示 / 非表示 (⌘Y)"), keywords: "Toggle Browsing History (⌘Y)", icon: "clock.arrow.circlepath") {
                store.toggleHistoryDrawer()
            },
            .action(id: "open-safari", title: L10n.tr("Safari で開く (⌘⇧O)"), keywords: "Open in Safari — DRM Handoff (⌘⇧O)", icon: "safari") {
                store.openCurrentInSafari()
            },
            .action(id: "toggle-sidebar", title: L10n.tr("サイドバーを表示 / 非表示 (⌘S)"), keywords: "Toggle Sidebar (⌘S)", icon: "sidebar.left") {
                store.toggleSidebar()
            },
            .action(id: "copy-url", title: L10n.tr("現在の URL をコピー (⌘⇧C)"), keywords: "Copy Current URL (⌘⇧C)", icon: "link") {
                store.copyCurrentURL()
            },
            .action(id: "clear-today", title: L10n.tr("フローのタブをすべて閉じる (⌘⇧K)"), keywords: "Clear Flow Tabs (⌘⇧K)", icon: "sparkles") {
                store.clearTodayTabs()
            },
            .action(id: "sleep-background", title: L10n.tr("裏のタブを休止してメモリを空ける"), keywords: "Sleep Background Tabs (Free Memory)", icon: "leaf.fill") {
                store.sleepAllBackgroundTabs()
            },
            .action(id: "spi-freeze-background", title: L10n.tr("裏のページを凍結 (WebKit SPI)"), keywords: "Freeze Background Pages (WebKit SPI)", icon: "snowflake") {
                Task { _ = await store.suspendAllBackgroundTabsSPI() }
            },
            .action(id: "toggle-resource-hud", title: L10n.tr("WebKit の資源使用量を表示 / 非表示"), keywords: "Toggle WebKit Resource Usage HUD", icon: "gauge.with.dots.needle.67percent") {
                store.toggleResourceOverlayHUD()
            },
            .action(id: "toggle-compositing-hud", title: L10n.tr("描画レイヤーの境界を表示 / 非表示"), keywords: "Toggle Compositing Borders & Repaint HUD", icon: "square.grid.3x3") {
                store.toggleCompositingBordersHUD()
            },
            .action(id: "bitwarden-sync", title: L10n.tr("Bitwarden: 保管庫とパスキーを同期"), keywords: "Bitwarden: Sync Vault & Passkeys", icon: "arrow.triangle.2.circlepath") {
                Task { await store.vault.sync() }
            },
            .action(id: "bitwarden-lock", title: L10n.tr("Bitwarden: 保管庫をロック"), keywords: "Bitwarden: Lock Vault", icon: "lock.fill") {
                Task { await store.vault.lock() }
            },
            .action(id: "split-view", title: L10n.tr("分割表示を開く / 閉じる (⌘E)"), keywords: "Split View", icon: "rectangle.split.2x1") {
                // コマンドバーを閉じる処理が先に走るよう、次の周回で開く。
                DispatchQueue.main.async { store.toggleSplit() }
            },
            .action(id: "new-space", title: L10n.tr("新規スペースを作成 (⌘⇧N)"), keywords: "Create New Space (⌘⇧N)", icon: "plus.square.on.square") {
                store.editingSpaceID = nil
                store.isSpaceEditorPresented = true
            }
        ]
    }

    internal var placeholderText: String {
        if let activeMode {
            return activeMode.placeholder
        }
        if modeState == .picker {
            return L10n.tr("モードを選択…")
        }
        switch store.commandBarMode {
        case .newTab:
            return L10n.string("commandBar.placeholder")
        case .editCurrentURL:
            return L10n.string("commandBar.placeholder")
        case .splitView:
            return L10n.tr("右に並べるタブを選ぶか、URL を入力…")
        case .newTabInFolder(let folderID):
            let name = store.activeSpace.folders.first(where: { $0.id == folderID })?.name ?? L10n.tr("フォルダ")
            return L10n.tr("\(name) に新規タブ…")
        }
    }
}
