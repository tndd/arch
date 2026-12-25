import AppKit
import SwiftUI

private enum CommandSuggestion: Identifiable {
    case openURL(input: String, displayURL: String)
    case searchWeb(query: String)
    case switchTab(space: Space, tab: BrowserTab)
    case action(id: String, title: String, icon: String, run: @MainActor () -> Void)

    var id: String {
        switch self {
        case .openURL(let input, _): return "url:\(input)"
        case .searchWeb(let query): return "search:\(query)"
        case .switchTab(_, let tab): return "tab:\(tab.id.uuidString)"
        case .action(let id, _, _, _): return "action:\(id)"
        }
    }
}

public struct CommandBarView: View {
    @Bindable public var store: BrowserStore
    @State private var query: String = ""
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
            return [.openURL(input: input, displayURL: displayURL)]

        case .search(let primaryQuery, let extraSuggestions):
            var items: [CommandSuggestion] = [.searchWeb(query: primaryQuery)]
            for suggestion in extraSuggestions {
                items.append(.searchWeb(query: suggestion))
            }
            return items
        }
    }

    private func builtInActions() -> [CommandSuggestion] {
        [
            .action(id: "pin-tab", title: "Add / Remove Active Tab from Stock (⌘D)", icon: "pin.fill") {
                store.togglePinActiveTab()
            },
            .action(id: "new-folder", title: "New Folder (⌘⇧F)", icon: "folder.badge.plus") {
                store.presentNewFolderSheet(parentFolderID: nil)
            },
            .action(id: "translate-page", title: "Translate Page On-Device (⌘⇧T)", icon: "translate") {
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
            return "Search or Enter URL..."
        case .editCurrentURL:
            return "Search or Enter URL..."
        case .newTabInFolder(let folderID):
            let name = store.activeSpace.folders.first(where: { $0.id == folderID })?.name ?? "Folder"
            return "New tab in \(name)..."
        }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            // Visual dimming only — never intercept clicks so tabs, tiles, and page controls respond on the first click.
            (store.activeTab == nil ? Color.clear : Color.black.opacity(0.28))
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                // Arc-style generous single-row search input
                HStack(spacing: 13) {
                    Image(systemName: "magnifyingglass")
                        .font(store.appearanceSettings.uiSymbolFont(size: 16.5, role: .emphasis))
                        .foregroundStyle(.secondary)

                    TextField(placeholderText, text: $query)
                        .textFieldStyle(.plain)
                        .font(store.appearanceSettings.uiFont(size: 17.5, role: .body))
                        .focused($isInputFocused)
                        .onSubmit {
                            executeSelected()
                        }
                        .onChange(of: query) { _, newValue in
                            selectedIndex = 0
                            scheduleSuggestionFetch(for: newValue)
                        }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)

                if !suggestions.isEmpty {
                    Divider()
                        .opacity(0.45)

                    VStack(spacing: 4) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                            suggestionRow(suggestion, isSelected: index == selectedIndex)
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                                .onTapGesture {
                                    selectedIndex = index
                                    executeSelected()
                                }
                                .onHover { hovering in
                                    if hovering {
                                        selectedIndex = index
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                }
            }
            .frame(maxWidth: 700)
            .background(
                OutsideClickMonitorView {
                    if store.isCommandBarPresented {
                        dismiss()
                    }
                }
            )
            .background(
                Color(.sRGB, red: 0.11, green: 0.11, blue: 0.13, opacity: 0.96),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 34, y: 16)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 40)
            .padding(.top, 165)
        }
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
                selectedIndex = (selectedIndex - 1 + suggestions.count) % suggestions.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !suggestions.isEmpty {
                selectedIndex = (selectedIndex + 1) % suggestions.count
            }
            return .handled
        }
    }

    @ViewBuilder
    private func suggestionRow(_ suggestion: CommandSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            switch suggestion {
            case .openURL(_, let displayURL):
                Image(systemName: "globe")
                    .font(.system(size: 15.5))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 24, height: 24)

                Text(displayURL)
                    .font(store.appearanceSettings.uiFont(size: 15, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 10)

                trailingPill(label: store.commandBarMode == .editCurrentURL ? "Go to URL" : "Open URL", isSelected: isSelected)

            case .searchWeb(let text):
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 24, height: 24)

                Text(text)
                    .font(store.appearanceSettings.uiFont(size: 15, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)

                trailingPill(label: "Search Google", isSelected: isSelected)

            case .switchTab(_, let tab):
                FaviconView(
                    host: URLResolver.host(for: tab.url),
                    iconURL: tab.faviconURL,
                    fallbackText: tab.displayTitle,
                    size: 18,
                    isDarkBackground: true
                )
                .frame(width: 24, height: 24)

                Text(tab.displayTitle)
                    .font(store.appearanceSettings.uiFont(size: 15, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 10)

                trailingPill(label: "Switch to Tab", isSelected: isSelected)

            case .action(_, let title, let icon, _):
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 24, height: 24)

                Text(title)
                    .font(store.appearanceSettings.uiFont(size: 15, role: isSelected ? .emphasis : .body))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Self.arcSelectionBlue : .clear)
        )
    }

    private func trailingPill(label: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(store.appearanceSettings.uiFont(size: 13.5, role: isSelected ? .emphasis : .body))
                .foregroundStyle(isSelected ? .white.opacity(0.95) : .secondary.opacity(0.75))

            Image(systemName: "arrow.right")
                .font(store.appearanceSettings.uiSymbolFont(size: 12, role: .label))
                .foregroundStyle(isSelected ? Self.arcSelectionBlue : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    isSelected ? Color.white : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 6)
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
                // Dismiss without animation delay so clicking a sidebar tab behind an open
                // command bar always reaches the target cleanly on the very first click (#72).
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    callback?()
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
