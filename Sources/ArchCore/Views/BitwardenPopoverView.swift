import AppKit
import SwiftUI

// MARK: - URL Bar Quick Vault Popover (Unlock / Autofill / TOTP / Passkey Count)

public struct BitwardenPopoverView: View {
    @Bindable public var store: BrowserStore
    public let embeddedInControlCenter: Bool
    @State private var masterPassword: String = ""
    @State private var searchQuery: String = ""
    @State private var showManualPasswordField: Bool = false
    @FocusState private var isPasswordFocused: Bool

    public init(store: BrowserStore, embeddedInControlCenter: Bool = false) {
        self.store = store
        self.embeddedInControlCenter = embeddedInControlCenter
    }

    private var filteredItems: [BitwardenVaultItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return store.vault.itemsForActiveSite
        }
        return store.vault.items.filter { item in
            item.name.lowercased().contains(q)
                || (item.login?.username?.lowercased().contains(q) ?? false)
                || (item.login?.uris?.contains(where: { $0.uri?.lowercased().contains(q) == true }) ?? false)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Bitwarden")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if store.vault.isUnlocked {
                    Button {
                        Task { await store.vault.sync() }
                    } label: {
                        if store.vault.isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("保管庫を同期"))

                    Button {
                        Task { await store.vault.lock() }
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("保管庫をロック"))
                }
            }

            if store.vault.cliPath == nil {
                cliMissingView
            } else if store.vault.status?.status == "unauthenticated" {
                unauthenticatedGuideView
            } else if !store.vault.isUnlocked {
                unlockView
            } else {
                unlockedVaultListView
            }

            if let err = store.vault.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .padding(14)
        .frame(width: embeddedInControlCenter ? nil : 368, alignment: .topLeading)
        .frame(minHeight: store.vault.isUnlocked ? 420 : 250, alignment: .top)
        .onAppear {
            Task { await store.vault.refreshStatus() }
        }
    }

    private var cliMissingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("Bitwarden CLI (`bw`) が見つかりません"))
                .font(.subheadline.weight(.medium))
            Text(L10n.tr("Homebrew で公式 CLI をインストールしてからログインしてください："))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("brew install bitwarden-cli && bw login")
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Button(L10n.tr("コピー")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install bitwarden-cli && bw login", forType: .string)
                    store.showToast(L10n.tr("インストールコマンドをコピーしました"))
                }
                .buttonStyle(PanelButtonStyle(compact: true))
            }
            .padding(7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var unauthenticatedGuideView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("Bitwarden に未ログインです"))
                .font(.subheadline.weight(.medium))
            Text(L10n.tr("初回のみターミナルで `bw login`（2FA 対応）を実行してください。その後は Arch 内から Touch ID で解錠・同期できます。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("bw login")
                    .font(.system(size: 11.5, design: .monospaced))
                Spacer()
                Button(L10n.tr("コピー")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("bw login", forType: .string)
                    store.showToast(L10n.tr("`bw login` をコピーしました"))
                }
                .buttonStyle(PanelButtonStyle(compact: true))
                Button(L10n.tr("再確認")) {
                    Task { await store.vault.refreshStatus() }
                }
                .buttonStyle(PanelButtonStyle(compact: true))
            }
            .padding(7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var unlockView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let email = store.vault.status?.userEmail, !email.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.circle")
                        .foregroundStyle(.secondary)
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.vault.hasStoredSession {
                Button {
                    Task { await store.vault.unlockWithTouchID(reopenSiteControlOnPasswords: embeddedInControlCenter) }
                } label: {
                    HStack(spacing: 8) {
                        if store.vault.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "touchid")
                                .font(.system(size: 16, weight: .medium))
                        }
                        Text(L10n.tr("Touch ID でアンロック"))
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .disabled(store.vault.isBusy)

                DisclosureGroup(L10n.tr("マスターパスワードで手動入力"), isExpanded: $showManualPasswordField) {
                    manualPasswordUnlockRow
                        .padding(.top, 6)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("初回のみマスターパスワードでアンロックすると、次回からは Touch ID だけで開けます。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                manualPasswordUnlockRow
            }
        }
        .onAppear {
            if !store.vault.hasStoredSession {
                isPasswordFocused = true
            }
        }
    }

    private var manualPasswordUnlockRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField(L10n.tr("マスターパスワードを入力…"), text: $masterPassword)
                .textFieldStyle(.roundedBorder)
                .focused($isPasswordFocused)
                .onSubmit {
                    submitUnlock()
                }

            HStack {
                Spacer()
                Button(L10n.tr("アンロック")) {
                    submitUnlock()
                }
                .buttonStyle(PanelButtonStyle(prominent: true, compact: true))
                .disabled(masterPassword.isEmpty || store.vault.isBusy)
            }
        }
    }

    private func submitUnlock() {
        let pw = masterPassword
        masterPassword = ""
        guard !pw.isEmpty else { return }
        Task { await store.vault.unlock(masterPassword: pw) }
    }

    private var unlockedVaultListView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(L10n.tr("Vault を検索 (\(store.vault.items.count) 件)…"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))

            let items = filteredItems
            if items.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "key.slash")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(searchQuery.isEmpty ? L10n.tr("このサイトに一致するログインはありません") : L10n.tr("一致するアイテムがありません"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if searchQuery.isEmpty && !store.vault.items.isEmpty {
                        Text(L10n.tr("上の検索欄から全 \(store.vault.items.count) 件を検索できます"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 280)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(items.prefix(30)) { item in
                            vaultItemRow(item)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 300, maxHeight: 410)
            }
        }
    }

    private func vaultItemRow(_ item: BitwardenVaultItem) -> some View {
        let totpCode = item.login?.totp.flatMap { TOTPGenerator.generate(from: $0) }
        let hasUsername = !(item.login?.username?.isEmpty ?? true)
        let hasPassword = !(item.login?.password?.isEmpty ?? true)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if !item.passkeys.isEmpty {
                            Image(systemName: "person.badge.key.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.accentColor)
                                .help("\(item.passkeys.count) Passkey(s) synced")
                        }
                    }
                    HStack(spacing: 6) {
                        if let user = item.login?.username, !user.isEmpty {
                            Text(user)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if hasPassword {
                            Text("••••••••")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 4)

                // Compact icon-only Copy Username button
                if hasUsername {
                    Button {
                        store.vault.copyUsername(for: item)
                    } label: {
                        Image(systemName: "person")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("ユーザー名をコピー"))
                }

                // Compact icon-only Copy Password button (concealed + auto-clears clipboard in 20s)
                if hasPassword {
                    Button {
                        store.vault.copyPassword(for: item)
                    } label: {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("パスワードをコピー（黒丸保護・20秒で自動消去）"))
                }

                Button(L10n.tr("入力")) {
                    store.vault.autofill(item)
                }
                .buttonStyle(PanelButtonStyle(prominent: true, compact: true))
            }

            if let code = totpCode {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("TOTP: \(code.digits)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    Text("(\(code.secondsRemaining)s)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.vault.copyTOTP(for: item)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("TOTP コードをコピー（20秒で自動消去）"))
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

