import AppKit
import SwiftUI

private enum CommandSuggestion: Identifiable {
    case openURL(input: String, displayURL: String)
    case searchWeb(query: String)
    case switchTab(space: Space, tab: BrowserTab, folderName: String?)
    case openHistory(entry: HistoryEntry, spaceBadge: HistorySpaceBadge?)
    case selectMode(mode: CommandBarSpecialMode)
    case calculation(expression: String, formatted: String, copyValue: String)
    /// `keywords` は表示名とは別の言語でも探せるようにするための語。
    case action(id: String, title: String, keywords: String = "", icon: String, run: @MainActor () -> Void)

    var id: String {
        switch self {
        case .openURL(let input, _): return "url:\(input)"
        case .searchWeb(let query): return "search:\(query)"
        case .switchTab(_, let tab, _): return "tab:\(tab.id.uuidString)"
        case .openHistory(let entry, _): return "history:\(entry.id.uuidString)"
        case .selectMode(let mode): return "mode:\(mode.rawValue)"
        case .calculation(let expr, _, _): return "calc:\(expr)"
        case .action(let id, _, _, _, _): return "action:\(id)"
        }
    }
}

public struct CommandBarView: View {
    @Bindable public var store: BrowserStore
    @State private var query: String = ""
    @State private var modeState: CommandBarModeState = .search
    @State private var keyboardPointer = NSEvent.mouseLocation
    @State private var selectedIndex: Int = 0
    @State private var remoteSuggestions: [String] = []
    @State private var suggestTask: Task<Void, Never>?
    @FocusState private var isInputFocused: Bool

    private static let maxVisibleTabs = 5
    private static let maxVisibleModeResults = 8
    private static let maxVisibleSearchSuggestions = 6
    private static let arcSelectionBlue = Color(.sRGB, red: 0.30, green: 0.34, blue: 0.96, opacity: 1.0)
    private static let archiveOrange = Color(.sRGB, red: 1.0, green: 0.62, blue: 0.16, opacity: 1.0)

    public init(store: BrowserStore) {
        self.store = store
    }

    private var targetFolderID: UUID? {
        if case .newTabInFolder(let folderID) = store.commandBarMode {
            return folderID
        }
        return nil
    }

    private var activeMode: CommandBarSpecialMode? { modeState.activeMode }

    private func modeAccentColor(_ mode: CommandBarSpecialMode) -> Color {
        switch mode {
        case .history: return Color(.sRGB, red: 0.38, green: 0.66, blue: 0.98)
        case .stock:   return Color(.sRGB, red: 0.56, green: 0.44, blue: 0.98)
        case .tabs:    return Color(.sRGB, red: 0.24, green: 0.78, blue: 0.62)
        case .archive: return Self.archiveOrange
        case .actions: return Color(.sRGB, red: 0.96, green: 0.48, blue: 0.52)
        case .calc:    return Color(.sRGB, red: 0.98, green: 0.78, blue: 0.24)
        }
    }

    private func buildSuggestions() -> [CommandSuggestion] {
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

    private func collectCrossSpaceTabCandidates() -> (candidates: [CommandBarTabCandidate], lookup: [UUID: (Space, BrowserTab, String?)]) {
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

    private func tabModeSuggestions(for rawQuery: String, stockOnly: Bool) -> [CommandSuggestion] {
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
    private func historySuggestions(for rawQuery: String, tab: HistoryPanelSubTab) -> [CommandSuggestion] {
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
                    title: "履歴ドロワーで「\(trimmed)」をすべて表示 (⌘↩)",
                    icon: "clock.arrow.circlepath"
                ) {
                    store.openHistoryDrawer(initialQuery: trimmed)
                }
            )
        }
        return results
    }

    private func matchedLocalSuggestions(for rawQuery: String, maxTabs: Int, maxHistory: Int) -> [CommandSuggestion] {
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

    private func matchingActions(_ filter: String) -> [CommandSuggestion] {
        let actions = builtInActions()
        let matched = filter.isEmpty ? actions : actions.filter { item in
            guard case .action(_, let title, let keywords, _, _) = item else { return false }
            return title.lowercased().contains(filter) || keywords.lowercased().contains(filter)
        }
        return Array(matched.prefix(Self.maxVisibleModeResults))
    }

    private func builtInActions() -> [CommandSuggestion] {
        [
            .action(id: "pin-tab", title: "タブをストックに追加 / 解除 (⌘D)", keywords: "Add / Remove Active Tab from Stock (⌘D)", icon: "pin.fill") {
                store.togglePinActiveTab()
            },
            .action(id: "new-folder", title: "新規フォルダ (⌘⇧F)", keywords: "New Folder (⌘⇧F)", icon: "folder.badge.plus") {
                store.beginNewFolderInline(parentFolderID: nil)
            },
            .action(id: "reopen-closed-tab", title: "閉じたタブを復元 (⌘⇧T)", keywords: "Reopen Closed Tab (⌘⇧T)", icon: "arrow.uturn.backward.circle") {
                _ = store.reopenLastClosedTab()
            },
            .action(id: "reload-page", title: "ページを再読み込み (⌘R)", keywords: "Reload Page (⌘R)", icon: "arrow.clockwise") {
                store.reloadActiveTab()
            },
            .action(id: "print-page", title: "印刷 / PDF に書き出し (⌘P)", keywords: "Print / Export PDF (⌘P)", icon: "printer") {
                store.printActiveTab()
            },
            .action(id: "translate-page", title: "ページを翻訳 (⌘⌥T)", keywords: "Translate Page On-Device (⌘⌥T)", icon: "translate") {
                store.translator.toggleActiveTab()
            },
            .action(id: "toggle-dark", title: "ページの配色を切り替え (⌘⇧D)", keywords: "Switch Page Colors (⌘⇧D)", icon: "circle.lefthalf.filled") {
                store.toggleDarkModeQuick()
            },
            .action(id: "toggle-adblock", title: "このサイトの広告ブロックを切り替え (⌘⇧B)", keywords: "Toggle Ad Blocker for Site (⌘⇧B)", icon: "shield.lefthalf.filled") {
                store.toggleAdBlockForCurrentSite()
            },
            .action(id: "toggle-history", title: "履歴を表示 / 非表示 (⌘Y)", keywords: "Toggle Browsing History (⌘Y)", icon: "clock.arrow.circlepath") {
                store.toggleHistoryDrawer()
            },
            .action(id: "open-safari", title: "Safari で開く (⌘⇧O)", keywords: "Open in Safari — DRM Handoff (⌘⇧O)", icon: "safari") {
                store.openCurrentInSafari()
            },
            .action(id: "toggle-sidebar", title: "サイドバーを表示 / 非表示 (⌘S)", keywords: "Toggle Sidebar (⌘S)", icon: "sidebar.left") {
                store.toggleSidebar()
            },
            .action(id: "copy-url", title: "現在の URL をコピー (⌘⇧C)", keywords: "Copy Current URL (⌘⇧C)", icon: "link") {
                store.copyCurrentURL()
            },
            .action(id: "clear-today", title: "フローのタブをすべて閉じる (⌘⇧K)", keywords: "Clear Flow Tabs (⌘⇧K)", icon: "sparkles") {
                store.clearTodayTabs()
            },
            .action(id: "sleep-background", title: "裏のタブを休止してメモリを空ける", keywords: "Sleep Background Tabs (Free Memory)", icon: "leaf.fill") {
                store.sleepAllBackgroundTabs()
            },
            .action(id: "spi-freeze-background", title: "裏のページを凍結 (WebKit SPI)", keywords: "Freeze Background Pages (WebKit SPI)", icon: "snowflake") {
                Task { _ = await store.suspendAllBackgroundTabsSPI() }
            },
            .action(id: "toggle-resource-hud", title: "WebKit の資源使用量を表示 / 非表示", keywords: "Toggle WebKit Resource Usage HUD", icon: "gauge.with.dots.needle.67percent") {
                store.toggleResourceOverlayHUD()
            },
            .action(id: "toggle-compositing-hud", title: "描画レイヤーの境界を表示 / 非表示", keywords: "Toggle Compositing Borders & Repaint HUD", icon: "square.grid.3x3") {
                store.toggleCompositingBordersHUD()
            },
            .action(id: "bitwarden-sync", title: "Bitwarden: 保管庫とパスキーを同期", keywords: "Bitwarden: Sync Vault & Passkeys", icon: "arrow.triangle.2.circlepath") {
                Task { await store.vault.sync() }
            },
            .action(id: "bitwarden-lock", title: "Bitwarden: 保管庫をロック", keywords: "Bitwarden: Lock Vault", icon: "lock.fill") {
                Task { await store.vault.lock() }
            },
            .action(id: "new-space", title: "新規スペースを作成 (⌘⇧N)", keywords: "Create New Space (⌘⇧N)", icon: "plus.square.on.square") {
                store.editingSpaceID = nil
                store.isSpaceEditorPresented = true
            }
        ]
    }

    private var placeholderText: String {
        if let activeMode {
            return activeMode.placeholder
        }
        if modeState == .picker {
            return "モードを選択…"
        }
        switch store.commandBarMode {
        case .newTab:
            return L10n.string("commandBar.placeholder")
        case .editCurrentURL:
            return L10n.string("commandBar.placeholder")
        case .newTabInFolder(let folderID):
            let name = store.activeSpace.folders.first(where: { $0.id == folderID })?.name ?? "フォルダ"
            return "\(name) に新規タブ…"
        }
    }

    public var body: some View {
        // 1描画あたり1回だけ計算し、二重スコアリング・ソートを防ぐ (#158 / リファクタ)
        let currentSuggestions = buildSuggestions()

        VStack(spacing: 0) {
            // Arc-style generous single-row search input
            HStack(spacing: 12) {
                if let activeMode {
                    modePillBadge(activeMode)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(store.appearanceSettings.uiSymbolFont(size: 18, role: .emphasis))
                        .foregroundStyle(.secondary)
                }

                TextField(placeholderText, text: $query)
                    .textFieldStyle(.plain)
                    .font(store.appearanceSettings.uiFont(size: 19, role: .body))
                    .focused($isInputFocused)
                    .onSubmit {
                        executeSelected(items: currentSuggestions)
                    }
                    .onChange(of: query) { oldValue, newValue in
                        // フォルダ内への新規タブでは特殊モードを使わないため、入力をそのまま扱う。
                        if targetFolderID == nil,
                           let next = modeState.consumingSpaces(oldQuery: oldValue, newQuery: newValue) {
                            withAnimation(.easeOut(duration: 0.14)) { modeState = next.state }
                            selectedIndex = 0
                            query = next.query
                            return
                        }
                        keyboardPointer = NSEvent.mouseLocation
                        selectedIndex = 0
                        scheduleSuggestionFetch(for: newValue)
                    }
                    .onKeyPress(.delete) {
                        guard let previous = modeState.deletingBackward(query: query) else { return .ignored }
                        returnToMode(previous)
                        return .handled
                    }

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)

            if !currentSuggestions.isEmpty {
                Divider()
                    .opacity(0.45)

                VStack(spacing: 4) {
                    ForEach(Array(currentSuggestions.enumerated()), id: \.element.id) { index, suggestion in
                        suggestionRow(suggestion, isSelected: index == selectedIndex)
                            .contentShape(RoundedRectangle(cornerRadius: 11))
                            .onTapGesture {
                                selectedIndex = index
                                executeSelected(items: currentSuggestions)
                            }
                            .onContinuousHover { phase in
                                if case .active = phase, NSEvent.mouseLocation != keyboardPointer {
                                    selectedIndex = index
                                }
                            }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            } else if activeMode == .calc && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                    .opacity(0.45)
                Text("数式を認識できませんでした（例: 1200 * 1.1）")
                    .font(store.appearanceSettings.uiFont(size: 13.5, role: .body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
            } else if let mode = activeMode, mode != .calc {
                Divider()
                    .opacity(0.45)
                Text("\(mode.title)に一致する項目がありません")
                    .font(store.appearanceSettings.uiFont(size: 13.5, role: .body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: 780)
        .background(
            OutsideClickMonitorView {
                if store.isCommandBarPresented {
                    dismiss()
                }
            }
        )
        .background(
            Color(.sRGB, red: 0.11, green: 0.11, blue: 0.13, opacity: 0.96),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 34, y: 16)
        .environment(\.colorScheme, .dark)
        .onAppear {
            if store.commandBarMode == .editCurrentURL {
                query = store.activeURLString
            } else {
                query = ""
            }
            modeState = .search
            selectedIndex = 0
            remoteSuggestions = []
            DispatchQueue.main.async {
                isInputFocused = true
            }
        }
        .onDisappear {
            suggestTask?.cancel()
            suggestTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            DispatchQueue.main.async {
                isInputFocused = true
            }
        }
        .onKeyPress(.escape) {
            if let previous = modeState.escaping() {
                returnToMode(previous)
                return .handled
            }
            dismiss()
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !currentSuggestions.isEmpty {
                keyboardPointer = NSEvent.mouseLocation
                selectedIndex = (selectedIndex - 1 + currentSuggestions.count) % currentSuggestions.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !currentSuggestions.isEmpty {
                keyboardPointer = NSEvent.mouseLocation
                selectedIndex = (selectedIndex + 1) % currentSuggestions.count
            }
            return .handled
        }
    }

    private func returnToMode(_ state: CommandBarModeState) {
        withAnimation(.easeOut(duration: 0.14)) {
            modeState = state
            query = ""
            selectedIndex = 0
        }
    }

    private func modePillBadge(_ mode: CommandBarSpecialMode) -> some View {
        let accent = modeAccentColor(mode)
        return HStack(spacing: 6) {
            Image(systemName: mode.iconName)
                .font(.system(size: 12, weight: .semibold))
            Text(mode.title)
                .font(store.appearanceSettings.uiFont(size: 13, role: .emphasis))
            Button {
                returnToMode(.search)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .opacity(0.75)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(accent.opacity(0.22), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(accent.opacity(0.62), lineWidth: 0.9)
        )
    }

    @ViewBuilder
    private func suggestionRow(_ suggestion: CommandSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 13) {
            switch suggestion {
            case .openURL(_, let displayURL):
                Image(systemName: "globe")
                    .font(.system(size: 16.5))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(displayURL)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 10)

                trailingPill(label: store.commandBarMode == .editCurrentURL ? L10n.string("commandBar.goToURL") : L10n.string("commandBar.openURL"), isSelected: isSelected)

            case .searchWeb(let text):
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(text)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)

                trailingPill(label: L10n.string("commandBar.searchGoogle"), isSelected: isSelected)

            case .switchTab(let space, let tab, let folderName):
                FaviconView(
                    host: URLResolver.host(for: tab.url),
                    iconURL: tab.faviconURL,
                    fallbackText: tab.displayTitle,
                    size: 20,
                    isDarkBackground: true
                )
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.displayTitle)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: isSelected ? .emphasis : .body))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    let subtitle = folderName.map { "\(tab.displayHost) ・ \($0)" } ?? tab.displayHost
                    Text(subtitle)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                let badge: String = {
                    if tab.isFavorite { return L10n.string("commandBar.switchGridTile") }
                    if tab.isPinned && space.id != store.activeSpaceID { return "ストック (\(space.name))" }
                    if tab.isPinned { return "ストック" }
                    if space.id != store.activeSpaceID { return "\(L10n.string("commandBar.switchTab")) (\(space.name))" }
                    return L10n.string("commandBar.switchTab")
                }()
                trailingPill(label: badge, isSelected: isSelected)

            case .openHistory(let entry, let spaceBadge):
                Image(systemName: entry.isArchived ? "archivebox.fill" : "clock.arrow.circlepath")
                    .font(.system(size: 15.5))
                    .foregroundStyle(
                        entry.isArchived
                            ? (isSelected ? .white : Self.archiveOrange)
                            : (isSelected ? .white : .secondary)
                    )
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: isSelected ? .emphasis : .body))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    let hostText = spaceBadge.map { "\(entry.displayHost) ・ \($0.name)" } ?? entry.displayHost
                    Text(hostText)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                trailingPill(label: entry.isArchived ? "アーカイブ" : L10n.string("commandBar.history"), isSelected: isSelected)

            case .selectMode(let mode):
                let accent = modeAccentColor(mode)
                Image(systemName: mode.iconName)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : accent)
                    .frame(width: 26, height: 26)
                    .background(
                        isSelected ? Color.white.opacity(0.18) : accent.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 7)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.title)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: .emphasis))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.94))
                        .lineLimit(1)
                    Text(mode.subtitle)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.78) : .secondary.opacity(0.8))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                trailingPill(label: "モードを開く", isSelected: isSelected)

            case .calculation(let expr, let formatted, _):
                Image(systemName: "equal.square.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? .white : modeAccentColor(.calc))
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(formatted)
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.96))
                        .lineLimit(1)
                    Text(expr)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                trailingPill(label: "結果をコピー", isSelected: isSelected)

            case .action(_, let title, _, let icon, _):
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                Text(title)
                    .font(store.appearanceSettings.uiFont(size: 16, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isSelected ? Self.arcSelectionBlue : .clear)
        )
    }

    private func trailingPill(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(store.appearanceSettings.uiFont(size: 14.5, role: isSelected ? .emphasis : .body))
                .foregroundStyle(isSelected ? .white.opacity(0.95) : .secondary.opacity(0.75))

            Image(systemName: "arrow.right")
                .font(store.appearanceSettings.uiSymbolFont(size: 13, role: .label))
                .foregroundStyle(isSelected ? Self.arcSelectionBlue : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    isSelected ? Color.white : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 7)
                )
        }
    }

    private func executeSelected(items: [CommandSuggestion]) {
        // 履歴モード中に ⌘↩ で検索語を引き継いだままフル履歴ドロワーへ遷移 (#158)
        if targetFolderID == nil, NSEvent.modifierFlags.contains(.command) {
            if activeMode == .history {
                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                dismiss()
                store.openHistoryDrawer(initialQuery: q)
                return
            }
        }

        guard !items.isEmpty else {
            // 特殊モード中・先頭スペースモード中は誤って Google 検索を開かない（フォルダ内新規タブ時は通常解釈）
            if targetFolderID == nil && modeState != .search {
                return
            }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                openByCurrentMode(trimmed)
            }
            dismiss()
            return
        }

        let safeIdx = max(0, min(selectedIndex, items.count - 1))
        let chosen = items[safeIdx]
        switch chosen {
        case .selectMode(let mode):
            withAnimation(.easeOut(duration: 0.14)) {
                modeState = .mode(mode)
                query = ""
                selectedIndex = 0
                remoteSuggestions = []
            }
            DispatchQueue.main.async {
                isInputFocused = true
            }
            return
        case .calculation(_, let formatted, let copyValue):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyValue, forType: .string)
            store.showToast("計算結果 \(formatted) をコピーしました")
            dismiss()
            return
        case .openURL(let input, _):
            openByCurrentMode(input)
        case .searchWeb(let text):
            openByCurrentMode(text)
        case .switchTab(let space, let tab, _):
            store.selectTab(tab.id, inSpaceID: space.id)
        case .openHistory(let entry, _):
            openByCurrentMode(entry.urlString)
        case .action(_, _, _, _, let run):
            run()
        }
        dismiss()
    }

    private func openByCurrentMode(_ input: String) {
        switch store.commandBarMode {
        case .newTab:
            store.openInputInNewTab(input)
        case .editCurrentURL:
            store.navigateActiveTab(to: input)
        case .newTabInFolder(let folderID):
            store.openInputInNewTab(input, folderID: folderID)
        }
    }

    private func scheduleSuggestionFetch(for rawQuery: String) {
        suggestTask?.cancel()
        suggestTask = nil

        guard modeState != .picker, CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(
            for: rawQuery,
            activeMode: targetFolderID == nil ? activeMode : nil
        ) else {
            remoteSuggestions = []
            return
        }

        let targetQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        suggestTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let fetched = await SearchSuggestionService.fetchSuggestions(
                for: targetQuery,
                limit: Self.maxVisibleSearchSuggestions
            )
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == targetQuery else {
                return
            }
            remoteSuggestions = fetched
        }
    }

    private func dismiss() {
        suggestTask?.cancel()
        suggestTask = nil
        store.isCommandBarPresented = false
    }
}

/// Pass-through NSView anchored to the command bar card bounds that dismisses
/// the command bar when clicking outside while letting the click proceed immediately.
private struct OutsideClickMonitorView: NSViewRepresentable {
    let onOutsideClick: @MainActor () -> Void

    func makeNSView(context: Context) -> OutsideClickAnchorNSView {
        let view = OutsideClickAnchorNSView()
        view.onOutsideClick = onOutsideClick
        return view
    }

    func updateNSView(_ nsView: OutsideClickAnchorNSView, context: Context) {
        nsView.onOutsideClick = onOutsideClick
        nsView.installMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: OutsideClickAnchorNSView, coordinator: ()) {
        nsView.removeMonitor()
    }
}

private final class OutsideClickAnchorNSView: NSView {
    var onOutsideClick: (@MainActor () -> Void)?
    nonisolated(unsafe) private var mouseMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    func installMonitorIfNeeded() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            if !self.bounds.contains(localPoint) {
                let callback = self.onOutsideClick
                // Defer dismissal to the next main-queue turn so AppKit delivers this
                // mouseDown directly to the target view (e.g. a sidebar tab or tile)
                // before SwiftUI tears down the CommandBar view hierarchy and resigns
                // the text field's first responder.
                DispatchQueue.main.async {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        callback?()
                    }
                }
            }
            return event
        }
    }

    func removeMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    deinit {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
    }
}
