import AppKit
import SwiftUI

internal enum CommandSuggestion: Identifiable {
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

/// 候補の何番目を選んでいるか。
@MainActor
@Observable
internal final class CommandBarSelection {
    var index = 0
}

private struct CommandBarSelectableRow<Content: View>: View {
    let selection: CommandBarSelection
    let index: Int
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(selection.index == index)
    }
}

public struct CommandBarView: View {
    @Bindable public var store: BrowserStore
    @State internal var query: String = ""
    @State internal var modeState: CommandBarModeState = .search
    @State internal var keyboardPointer = NSEvent.mouseLocation
    @State private var selection = CommandBarSelection()
    /// 本体の `body` では読まない。読むと、選択が動くたびに候補の検索からやり直しになる。
    internal var selectedIndex: Int {
        get { selection.index }
        nonmutating set { if selection.index != newValue { selection.index = newValue } }
    }
    @State internal var remoteSuggestions: [String] = []
    @State internal var suggestTask: Task<Void, Never>?
    @FocusState internal var isInputFocused: Bool

    internal static let maxVisibleTabs = 5
    internal static let maxVisibleModeResults = 8
    internal static let maxVisibleSearchSuggestions = 6
    internal static let arcSelectionBlue = Color(.sRGB, red: 0.30, green: 0.34, blue: 0.96, opacity: 1.0)
    internal static let archiveOrange = Color(.sRGB, red: 1.0, green: 0.62, blue: 0.16, opacity: 1.0)

    public init(store: BrowserStore) {
        self.store = store
    }

    internal var targetFolderID: UUID? {
        if case .newTabInFolder(let folderID) = store.commandBarMode {
            return folderID
        }
        return nil
    }

    internal var activeMode: CommandBarSpecialMode? { modeState.activeMode }

    internal func modeAccentColor(_ mode: CommandBarSpecialMode) -> Color {
        switch mode {
        case .history: return Color(.sRGB, red: 0.38, green: 0.66, blue: 0.98)
        case .stock:   return Color(.sRGB, red: 0.56, green: 0.44, blue: 0.98)
        case .tabs:    return Color(.sRGB, red: 0.24, green: 0.78, blue: 0.62)
        case .archive: return Self.archiveOrange
        case .actions: return Color(.sRGB, red: 0.96, green: 0.48, blue: 0.52)
        case .calc:    return Color(.sRGB, red: 0.98, green: 0.78, blue: 0.24)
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
                        CommandBarSelectableRow(selection: selection, index: index) { isSelected in
                            suggestionRow(suggestion, isSelected: isSelected)
                        }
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
                Text(L10n.tr("数式を認識できませんでした（例: 1200 * 1.1）"))
                    .font(store.appearanceSettings.uiFont(size: 13.5, role: .body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
            } else if let mode = activeMode, mode != .calc {
                Divider()
                    .opacity(0.45)
                Text(L10n.tr("\(mode.title)に一致する項目がありません"))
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

    internal func returnToMode(_ state: CommandBarModeState) {
        withAnimation(.easeOut(duration: 0.14)) {
            modeState = state
            query = ""
            selectedIndex = 0
        }
    }

    internal func executeSelected(items: [CommandSuggestion]) {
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
            store.showToast(L10n.tr("計算結果 \(formatted) をコピーしました"))
            dismiss()
            return
        case .openURL(let input, _):
            openByCurrentMode(input)
        case .searchWeb(let text):
            openByCurrentMode(text)
        case .switchTab(let space, let tab, _):
            if store.commandBarMode == .splitView {
                // 別のスペースのタブは移さず、同じページをこのスペースで開く。
                if tab.isFavorite || space.id == store.activeSpaceID {
                    store.openSplit(with: tab.id)
                } else {
                    store.openInputInSplit(tab.urlString)
                }
            } else {
                store.selectTab(tab.id, inSpaceID: space.id)
            }
        case .openHistory(let entry, _):
            openByCurrentMode(entry.urlString)
        case .action(_, _, _, _, let run):
            run()
        }
        dismiss()
    }

    internal func openByCurrentMode(_ input: String) {
        switch store.commandBarMode {
        case .newTab:
            store.openInputInNewTab(input)
        case .editCurrentURL:
            store.navigateActiveTab(to: input)
        case .newTabInFolder(let folderID):
            store.openInputInNewTab(input, folderID: folderID)
        case .splitView:
            store.openInputInSplit(input)
        }
    }

    internal func scheduleSuggestionFetch(for rawQuery: String) {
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

    internal func dismiss() {
        suggestTask?.cancel()
        suggestTask = nil
        store.isCommandBarPresented = false
    }
}
