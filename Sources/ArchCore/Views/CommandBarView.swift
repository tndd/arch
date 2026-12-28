import AppKit
import SwiftUI

private enum CommandSuggestion: Identifiable {
    case openURL(input: String, displayURL: String)
    case searchWeb(query: String)
    case switchTab(space: Space, tab: BrowserTab)
    case openHistory(entry: HistoryEntry)
    case action(id: String, title: String, icon: String, run: @MainActor () -> Void)

    var id: String {
        switch self {
        case .openURL(let input, _): return "url:\(input)"
        case .searchWeb(let query): return "search:\(query)"
        case .switchTab(_, let tab): return "tab:\(tab.id.uuidString)"
        case .openHistory(let entry): return "history:\(entry.id.uuidString)"
        case .action(let id, _, _, _): return "action:\(id)"
        }
    }
}

public struct CommandBarView: View {
    @Bindable public var store: BrowserStore
    @State private var query: String = ""
    @State private var keyboardPointer = NSEvent.mouseLocation
    @State private var selectedIndex: Int = 0
    @State private var remoteSuggestions: [String] = []
    @State private var suggestTask: Task<Void, Never>?
    @FocusState private var isInputFocused: Bool

    private static let maxVisibleTabs = 5
    private static let maxVisibleSearchSuggestions = 6
    private static let arcSelectionBlue = Color(.sRGB, red: 0.30, green: 0.34, blue: 0.96, opacity: 1.0)

    public init(store: BrowserStore) {
        self.store = store
    }

    private var targetFolderID: UUID? {
        if case .newTabInFolder(let folderID) = store.commandBarMode {
            return folderID
        }
        return nil
    }

    private var suggestions: [CommandSuggestion] {
        switch CommandBarSuggestionPlanner.plan(
            rawQuery: query,
            remoteSuggestions: remoteSuggestions,
            maxSuggestions: Self.maxVisibleSearchSuggestions
        ) {
        case .actions(let filter):
            let actions = builtInActions()
            let matched = filter.isEmpty ? actions : actions.filter { item in
                if case .action(_, let title, _, _) = item {
                    return title.lowercased().contains(filter)
                }
                return false
            }
            return Array(matched.prefix(Self.maxVisibleTabs))

        case .recentTabs:
            guard targetFolderID == nil else { return [] }
            var items: [CommandSuggestion] = []
            var seenIDs = Set<UUID>()
            let activeSpace = store.activeSpace
            let activeCombined = (store.sharedFavorites + activeSpace.tabs)
                .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            for tab in activeCombined where seenIDs.insert(tab.id).inserted {
                items.append(.switchTab(space: activeSpace, tab: tab))
                if items.count >= Self.maxVisibleTabs {
                    return items
                }
            }
            for space in store.activeSpaces where space.id != activeSpace.id {
                let tabs = space.tabs.sorted { $0.lastAccessedAt > $1.lastAccessedAt }
                for tab in tabs where seenIDs.insert(tab.id).inserted {
                    items.append(.switchTab(space: space, tab: tab))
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

    private func matchedLocalSuggestions(for rawQuery: String, maxTabs: Int, maxHistory: Int) -> [CommandSuggestion] {
        let activeSpace = store.activeSpace
        var openTabCandidates: [CommandBarTabCandidate] = []
        var tabLookup: [UUID: (Space, BrowserTab)] = [:]

        for fav in store.sharedFavorites {
            let rt = store.runtimeState(for: fav.id)
            openTabCandidates.append(CommandBarTabCandidate(
                tabID: fav.id,
                spaceID: activeSpace.id,
                spaceName: activeSpace.name,
                title: rt?.title ?? fav.title,
                customTitle: fav.customTitle,
                urlString: rt?.url?.absoluteString ?? fav.urlString,
                isFavorite: true,
                lastAccessedAt: fav.lastAccessedAt
            ))
            tabLookup[fav.id] = (activeSpace, fav)
        }
        for space in store.activeSpaces {
            for tab in space.tabs {
                let rt = store.runtimeState(for: tab.id)
                openTabCandidates.append(CommandBarTabCandidate(
                    tabID: tab.id,
                    spaceID: space.id,
                    spaceName: space.name,
                    title: rt?.title ?? tab.title,
                    customTitle: tab.customTitle,
                    urlString: rt?.url?.absoluteString ?? tab.urlString,
                    isFavorite: false,
                    lastAccessedAt: tab.lastAccessedAt
                ))
                tabLookup[tab.id] = (space, tab)
            }
        }

        var historyLookup: [UUID: HistoryEntry] = [:]
        let historyCandidates: [CommandBarHistoryCandidate] = store.history.prefix(300).map { entry in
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
                result.append(.switchTab(space: pair.0, tab: pair.1))
            }
        }
        for histMatch in matches.history {
            if let entry = historyLookup[histMatch.id] {
                result.append(.openHistory(entry: entry))
            }
        }
        return result
    }

    private func builtInActions() -> [CommandSuggestion] {
        [
            .action(id: "pin-tab", title: "Add / Remove Active Tab from Stock (⌘D)", icon: "pin.fill") {
                store.togglePinActiveTab()
            },
            .action(id: "new-folder", title: "New Folder (⌘⇧F)", icon: "folder.badge.plus") {
                store.beginNewFolderInline(parentFolderID: nil)
            },
            .action(id: "reopen-closed-tab", title: "Reopen Closed Tab (⌘⇧T)", icon: "arrow.uturn.backward.circle") {
                _ = store.reopenLastClosedTab()
            },
            .action(id: "reload-page", title: "Reload Page (⌘R)", icon: "arrow.clockwise") {
                store.reloadActiveTab()
            },
            .action(id: "print-page", title: "Print / Export PDF (⌘P)", icon: "printer") {
                store.printActiveTab()
            },
            .action(id: "translate-page", title: "Translate Page On-Device (⌘⌥T)", icon: "translate") {
                store.toggleOrTranslateActiveTab()
            },
            .action(id: "toggle-dark", title: "Toggle Forced Dark Mode (⌘⇧D)", icon: "moon.fill") {
                store.toggleDarkModeQuick()
            },
            .action(id: "toggle-adblock", title: "Toggle Ad Blocker for Site (⌘⇧B)", icon: "shield.lefthalf.filled") {
                store.toggleAdBlockForCurrentSite()
            },
            .action(id: "toggle-history", title: "Toggle Browsing History (⌘Y)", icon: "clock.arrow.circlepath") {
                store.toggleHistoryDrawer()
            },
            .action(id: "open-safari", title: "Open in Safari — DRM Handoff (⌘⇧O)", icon: "safari") {
                store.openCurrentInSafari()
            },
            .action(id: "toggle-sidebar", title: "Toggle Sidebar (⌘S)", icon: "sidebar.left") {
                store.toggleSidebar()
            },
            .action(id: "copy-url", title: "Copy Current URL (⌘⇧C)", icon: "link") {
                store.copyCurrentURL()
            },
            .action(id: "clear-today", title: "Clear Flow Tabs (⌘⇧K)", icon: "sparkles") {
                store.clearTodayTabs()
            },
            .action(id: "sleep-background", title: "Sleep Background Tabs (Free Memory)", icon: "leaf.fill") {
                store.sleepAllBackgroundTabs()
            },
            .action(id: "spi-freeze-background", title: "Freeze Background Pages (WebKit SPI)", icon: "snowflake") {
                Task { _ = await store.suspendAllBackgroundTabsSPI() }
            },
            .action(id: "toggle-resource-hud", title: "Toggle WebKit Resource Usage HUD", icon: "gauge.with.dots.needle.67percent") {
                store.toggleResourceOverlayHUD()
            },
            .action(id: "toggle-compositing-hud", title: "Toggle Compositing Borders & Repaint HUD", icon: "square.grid.3x3") {
                store.toggleCompositingBordersHUD()
            },
            .action(id: "bitwarden-sync", title: "Bitwarden: Sync Vault & Passkeys", icon: "arrow.triangle.2.circlepath") {
                Task { await store.syncBitwarden() }
            },
            .action(id: "bitwarden-lock", title: "Bitwarden: Lock Vault", icon: "lock.fill") {
                Task { await store.lockBitwarden() }
            },
            .action(id: "new-space", title: "Create New Space (⌘⇧N)", icon: "plus.square.on.square") {
                store.editingSpaceID = nil
                store.isSpaceEditorPresented = true
            }
        ]
    }

    private var placeholderText: String {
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
        VStack(spacing: 0) {
            // Arc-style generous single-row search input
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass")
                    .font(store.appearanceSettings.uiSymbolFont(size: 18, role: .emphasis))
                    .foregroundStyle(.secondary)

                TextField(placeholderText, text: $query)
                    .textFieldStyle(.plain)
                    .font(store.appearanceSettings.uiFont(size: 19, role: .body))
                    .focused($isInputFocused)
                    .onSubmit {
                        executeSelected()
                    }
                    .onChange(of: query) { _, newValue in
                        keyboardPointer = NSEvent.mouseLocation
                        selectedIndex = 0
                        scheduleSuggestionFetch(for: newValue)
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

            if !suggestions.isEmpty {
                Divider()
                    .opacity(0.45)

                VStack(spacing: 4) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        suggestionRow(suggestion, isSelected: index == selectedIndex)
                            .contentShape(RoundedRectangle(cornerRadius: 11))
                            .onTapGesture {
                                selectedIndex = index
                                executeSelected()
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
            dismiss()
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !suggestions.isEmpty {
                keyboardPointer = NSEvent.mouseLocation
                selectedIndex = (selectedIndex - 1 + suggestions.count) % suggestions.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !suggestions.isEmpty {
                keyboardPointer = NSEvent.mouseLocation
                selectedIndex = (selectedIndex + 1) % suggestions.count
            }
            return .handled
        }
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

            case .switchTab(let space, let tab):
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
                    Text(tab.displayHost)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                let badge = tab.isFavorite
                    ? L10n.string("commandBar.switchGridTile")
                    : (space.id != store.activeSpaceID ? "\(L10n.string("commandBar.switchTab")) (\(space.name))" : L10n.string("commandBar.switchTab"))
                trailingPill(label: badge, isSelected: isSelected)

            case .openHistory(let entry):
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 15.5))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle)
                        .font(store.appearanceSettings.uiFont(size: 15.5, role: isSelected ? .emphasis : .body))
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(entry.displayHost)
                        .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                        .foregroundStyle(isSelected ? .white.opacity(0.76) : .secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 10)

                trailingPill(label: L10n.string("commandBar.history"), isSelected: isSelected)

            case .action(_, let title, let icon, _):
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

    private func executeSelected() {
        let items = suggestions
        guard !items.isEmpty else {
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
        case .openURL(let input, _):
            openByCurrentMode(input)
        case .searchWeb(let text):
            openByCurrentMode(text)
        case .switchTab(let space, let tab):
            store.selectTab(tab.id, inSpaceID: space.id)
        case .openHistory(let entry):
            openByCurrentMode(entry.urlString)
        case .action(_, _, _, let run):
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

        guard CommandBarSuggestionPlanner.shouldFetchRemoteSuggestions(for: rawQuery) else {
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
