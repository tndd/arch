import AppKit
import SwiftUI

internal struct FindInPageBarView: View {
    @Bindable var store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    private var hasNoMatches: Bool {
        store.findHasExecuted && !store.findBarQuery.isEmpty && store.findTotalMatches == 0
    }

    private var matchBadgeText: String {
        guard !store.findBarQuery.isEmpty else { return "" }
        if !store.findHasExecuted { return "" }
        if store.findTotalMatches == 0 { return "0 / 0" }
        return "\(store.findMatchIndex) / \(store.findTotalMatches)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                L10n.tr("ページ内を検索"),
                text: Binding(
                    get: { store.findBarQuery },
                    set: { store.updateFindQuery($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(store.appearanceSettings.uiFont(size: 13, role: .body))
            .frame(width: 190)
            .focused($isFocused)
            .onSubmit {
                if NSEvent.modifierFlags.contains(.shift) {
                    store.findPreviousInPage()
                } else {
                    store.findNextInPage()
                }
            }

            if !matchBadgeText.isEmpty {
                Text(matchBadgeText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(hasNoMatches ? Color.red : Color.secondary)
                    .padding(.horizontal, 4)
            }

            Divider()
                .frame(height: 14)

            Button {
                store.findPreviousInPage()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.findBarQuery.isEmpty)
            .help(L10n.tr("前を検索 (⌘⇧G)"))

            Button {
                store.findNextInPage()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.findBarQuery.isEmpty)
            .help(L10n.tr("次を検索 (⌘G)"))

            Button {
                store.dismissFindBar()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("閉じる (Esc)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    hasNoMatches
                        ? Color.red.opacity(0.55)
                        : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 12, y: 4)
        .foregroundStyle(.primary)
        .onAppear {
            focusAndSelectAll()
        }
        .onChange(of: store.findBarFocusRequestID) { _, _ in
            focusAndSelectAll()
        }
        .onKeyPress(.escape) {
            store.dismissFindBar()
            return .handled
        }
    }

    private func focusAndSelectAll() {
        DispatchQueue.main.async {
            isFocused = true
            DispatchQueue.main.async {
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.selectAll(nil)
                }
            }
        }
    }
}
