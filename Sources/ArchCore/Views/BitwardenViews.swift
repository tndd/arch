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
            return store.matchingBitwardenItemsForActiveSite
        }
        return store.bitwardenItems.filter { item in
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
                if store.isBitwardenUnlocked {
                    Button {
                        Task { await store.syncBitwarden() }
                    } label: {
                        if store.isBitwardenBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Sync Bitwarden Vault")

                    Button {
                        Task { await store.lockBitwarden() }
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .help("Lock Bitwarden Vault")
                }
            }

            if store.resolvedBitwardenCLIPath == nil {
                cliMissingView
            } else if store.bitwardenStatus?.status == "unauthenticated" {
                unauthenticatedGuideView
            } else if !store.isBitwardenUnlocked {
                unlockView
            } else {
                unlockedVaultListView
            }

            if let err = store.bitwardenErrorMessage, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .padding(14)
        .frame(width: embeddedInControlCenter ? nil : 368, alignment: .topLeading)
        .frame(minHeight: store.isBitwardenUnlocked ? 420 : 250, alignment: .top)
        .onAppear {
            Task { await store.refreshBitwardenStatus() }
        }
    }

    private var cliMissingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bitwarden CLI (`bw`) が見つかりません")
                .font(.subheadline.weight(.medium))
            Text("Homebrew で公式 CLI をインストールしてからログインしてください：")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("brew install bitwarden-cli && bw login")
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Button("コピー") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install bitwarden-cli && bw login", forType: .string)
                    store.showToast("Copied install command")
                }
                .controlSize(.mini)
            }
            .padding(7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var unauthenticatedGuideView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bitwarden に未ログインです")
                .font(.subheadline.weight(.medium))
            Text("初回のみターミナルで `bw login`（2FA 対応）を実行してください。その後は Arch 内から Touch ID で解錠・同期できます。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("bw login")
                    .font(.system(size: 11.5, design: .monospaced))
                Spacer()
                Button("コピー") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("bw login", forType: .string)
                    store.showToast("Copied `bw login`")
                }
                .controlSize(.mini)
                Button("再確認") {
                    Task { await store.refreshBitwardenStatus() }
                }
                .controlSize(.mini)
            }
            .padding(7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var unlockView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let email = store.bitwardenStatus?.userEmail, !email.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.circle")
                        .foregroundStyle(.secondary)
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.hasStoredBitwardenKeychainSession {
                Button {
                    Task { await store.unlockBitwardenWithTouchID(reopenSiteControlOnPasswords: embeddedInControlCenter) }
                } label: {
                    HStack(spacing: 8) {
                        if store.isBitwardenBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "touchid")
                                .font(.system(size: 16, weight: .medium))
                        }
                        Text("Touch ID でアンロック")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isBitwardenBusy)

                DisclosureGroup("マスターパスワードで手動入力", isExpanded: $showManualPasswordField) {
                    manualPasswordUnlockRow
                        .padding(.top, 6)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text("初回のみマスターパスワードでアンロックすると、次回からは Touch ID だけで開けます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                manualPasswordUnlockRow
            }
        }
        .onAppear {
            if !store.hasStoredBitwardenKeychainSession {
                isPasswordFocused = true
            }
        }
    }

    private var manualPasswordUnlockRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("マスターパスワードを入力…", text: $masterPassword)
                .textFieldStyle(.roundedBorder)
                .focused($isPasswordFocused)
                .onSubmit {
                    submitUnlock()
                }

            HStack {
                Spacer()
                Button("アンロック") {
                    submitUnlock()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(masterPassword.isEmpty || store.isBitwardenBusy)
            }
        }
    }

    private func submitUnlock() {
        let pw = masterPassword
        masterPassword = ""
        guard !pw.isEmpty else { return }
        Task { await store.unlockBitwarden(masterPassword: pw) }
    }

    private var unlockedVaultListView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Vault を検索 (\(store.bitwardenItems.count) 件)…", text: $searchQuery)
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
                    Text(searchQuery.isEmpty ? "このサイトに一致するログインはありません" : "一致するアイテムがありません")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if searchQuery.isEmpty && !store.bitwardenItems.isEmpty {
                        Text("上の検索欄から全 \(store.bitwardenItems.count) 件を検索できます")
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
                        store.copyBitwardenUsername(for: item)
                    } label: {
                        Image(systemName: "person")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help("ユーザー名をコピー")
                }

                // Compact icon-only Copy Password button (concealed + auto-clears clipboard in 20s)
                if hasPassword {
                    Button {
                        store.copyBitwardenPassword(for: item)
                    } label: {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 24, height: 22)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help("パスワードをコピー（黒丸保護・20秒で自動消去）")
                }

                Button("入力") {
                    store.autofillBitwardenItem(item)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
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
                        store.copyBitwardenTOTP(for: item)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                    .help("TOTP コードをコピー（20秒で自動消去）")
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Native Passkey (WebAuthn) Approval Sheet Overlay

public struct PasskeyApprovalOverlayView: View {
    @Bindable public var store: BrowserStore
    @State private var masterPassword: String = ""
    @State private var didAutoTriggerTouchID: Bool = false

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        if let prompt = store.pendingWebAuthnPrompt {
            ZStack {
                Color.black.opacity(0.36)
                    .ignoresSafeArea()
                    .onTapGesture {
                        store.cancelWebAuthnPrompt()
                    }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            switch prompt {
                            case .get:
                                Text("Bitwarden パスキーでサインイン")
                                    .font(.system(size: 15, weight: .semibold))
                            case .create:
                                Text("新しいパスキーを Bitwarden に保存")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            Text(prompt.rpId)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    if !store.isBitwardenUnlocked {
                        inlineUnlockSection
                    } else {
                        switch prompt {
                        case .get(let req):
                            getPasskeyBody(req)
                        case .create(let req):
                            createPasskeyBody(req)
                        }
                    }

                    if let err = store.bitwardenErrorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Divider().opacity(0.25)

                    HStack {
                        Button("システム標準へ切替") {
                            store.fallbackWebAuthnToSystem()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                        Spacer()

                        Button("キャンセル") {
                            store.cancelWebAuthnPrompt()
                        }
                        .keyboardShortcut(.escape, modifiers: [])
                    }
                }
                .padding(18)
                .frame(width: 390)
                .background(
                    Color(.sRGB, red: 0.13, green: 0.13, blue: 0.16, opacity: 0.98),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                )
                .environment(\.colorScheme, .dark)
            }
        }
    }

    private var inlineUnlockSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bitwarden Vault がロックされています。アンロックするとパスキーを使用できます。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.hasStoredBitwardenKeychainSession {
                Button {
                    Task { await store.unlockBitwardenWithTouchID(reopenSiteControlOnPasswords: false) }
                } label: {
                    Label("Touch ID で Bitwarden をアンロック", systemImage: "touchid")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBitwardenBusy)
            }

            HStack {
                SecureField("マスターパスワード", text: $masterPassword)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let pw = masterPassword
                        masterPassword = ""
                        Task { await store.unlockBitwarden(masterPassword: pw) }
                    }
                Button("解錠") {
                    let pw = masterPassword
                    masterPassword = ""
                    Task { await store.unlockBitwarden(masterPassword: pw) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(masterPassword.isEmpty || store.isBitwardenBusy)
            }
        }
        .onAppear {
            guard !didAutoTriggerTouchID,
                  !store.isBitwardenUnlocked,
                  store.hasStoredBitwardenKeychainSession,
                  !store.isBitwardenBusy else { return }
            didAutoTriggerTouchID = true
            Task { await store.unlockBitwardenWithTouchID() }
        }
    }

    @ViewBuilder
    private func getPasskeyBody(_ req: WebAuthnGetRequest) -> some View {
        let matches = store.matchingPasskeys(for: req)
        if matches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Bitwarden に `\(req.rpId)` 用のパスキーが見つかりません。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Button("Vault を今すぐ同期") {
                    Task { await store.syncBitwarden() }
                }
                .controlSize(.small)
                .disabled(store.isBitwardenBusy)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(matches) { cred in
                    Button {
                        Task { await store.approveWebAuthnGet(credential: cred) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: store.bitwardenSettings.requireTouchIDForPasskeys ? "touchid" : "key.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cred.displayAccount)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(cred.rpName ?? cred.rpId)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("サインイン")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func createPasskeyBody(_ req: WebAuthnCreateRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("サイト", value: req.rpName.isEmpty ? req.rpId : req.rpName)
                LabeledContent("アカウント", value: req.userName.isEmpty ? req.userDisplayName : req.userName)
                LabeledContent("保存先", value: "Bitwarden Vault (自動同期)")
            }
            .font(.system(size: 12.5))

            Button {
                Task { await store.approveWebAuthnCreate() }
            } label: {
                HStack {
                    if store.isBitwardenBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: store.bitwardenSettings.requireTouchIDForPasskeys ? "touchid" : "key.fill")
                    }
                    Text("パスキーを作成して Bitwarden に保存")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBitwardenBusy)
        }
    }
}

// MARK: - Subtle Save Password Prompt Overlay

public struct SavePasswordBannerOverlayView: View {
    @Bindable public var store: BrowserStore

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        if let prompt = store.pendingSavePasswordPrompt {
            VStack {
                HStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("Bitwarden にログインを保存しますか？")
                                .font(.system(size: 13, weight: .semibold))
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(prompt.host)
                                .font(.system(size: 12, weight: .medium))
                            if !prompt.username.isEmpty {
                                Text(prompt.username)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack {
                            Button("保存しない") {
                                store.dismissSavePasswordPrompt()
                            }
                            .controlSize(.small)
                            Spacer()
                            Button("Bitwarden に保存") {
                                Task { await store.confirmSavePasswordToBitwarden() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.isBitwardenBusy)
                        }
                    }
                    .padding(14)
                    .frame(width: 290)
                    .background(
                        Color(.sRGB, red: 0.13, green: 0.13, blue: 0.16, opacity: 0.97),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(.white.opacity(0.14), lineWidth: 1)
                    )
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 16)
                    .padding(.trailing, 16)
                }
                Spacer()
            }
        }
    }
}

// MARK: - Settings Tab (`⌘,` -> Bitwarden)

public struct BitwardenSettingsTabView: View {
    @Bindable public var store: BrowserStore
    @State private var serverInput: String = ""
    @State private var masterPassword: String = ""

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        Form {
            Section("Bitwarden CLI と同期状態") {
                Toggle("Bitwarden 連携を有効化", isOn: Binding(
                    get: { store.bitwardenSettings.isEnabled },
                    set: { val in store.updateBitwardenSettings { $0.isEnabled = val } }
                ))

                if let cliPath = store.resolvedBitwardenCLIPath {
                    LabeledContent("CLI バイナリ", value: cliPath)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("`bw` CLI がインストールされていません", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        HStack {
                            Text("brew install bitwarden-cli && bw login")
                                .font(.system(size: 11, design: .monospaced))
                            Spacer()
                            Button("コピー") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("brew install bitwarden-cli && bw login", forType: .string)
                                store.showToast("Homebrew コマンドをコピーしました")
                            }
                            .controlSize(.mini)
                        }
                    }
                }

                LabeledContent("保管庫の状態", value: statusSummary)
                if let email = store.bitwardenStatus?.userEmail, !email.isEmpty {
                    LabeledContent("アカウント", value: email)
                }
                if store.isBitwardenUnlocked {
                    let passkeyCount = store.bitwardenItems.reduce(0) { $0 + $1.passkeys.count }
                    LabeledContent("同期済みアイテム", value: "ログイン \(store.bitwardenItems.count) 件 / パスキー \(passkeyCount) 件")
                }

                HStack {
                    if store.isBitwardenUnlocked {
                        Button("今すぐ同期") {
                            Task { await store.syncBitwarden() }
                        }
                        .disabled(store.isBitwardenBusy)
                        Button("保管庫をロック") {
                            Task { await store.lockBitwarden() }
                        }
                    } else if store.resolvedBitwardenCLIPath != nil && store.bitwardenStatus?.status != "unauthenticated" {
                        if store.hasStoredBitwardenKeychainSession {
                            Button("Touch ID でロック解除") {
                                Task { await store.unlockBitwardenWithTouchID() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.isBitwardenBusy)
                        }
                        SecureField("マスターパスワード", text: $masterPassword)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { unlockWithInput() }
                        Button("ロック解除") { unlockWithInput() }
                            .disabled(masterPassword.isEmpty || store.isBitwardenBusy)
                    }
                    Spacer()
                    if store.hasStoredBitwardenKeychainSession {
                        Button("Touch ID 情報を削除", role: .destructive) {
                            Task { await store.forgetBitwardenTouchIDCredentials() }
                        }
                    }
                    Button("状態を更新") {
                        Task { await store.refreshBitwardenStatus() }
                    }
                }
            }

            Section("パスキーと自動入力") {
                Toggle("Bitwarden 保管庫経由でパスキー（WebAuthn）を使用", isOn: Binding(
                    get: { store.bitwardenSettings.enablePasskeyBridge },
                    set: { val in store.updateBitwardenSettings { $0.enablePasskeyBridge = val } }
                ))
                .disabled(!store.bitwardenSettings.isEnabled)

                Toggle("パスキーでのログイン／作成前に Touch ID を要求", isOn: Binding(
                    get: { store.bitwardenSettings.requireTouchIDForPasskeys },
                    set: { val in store.updateBitwardenSettings { $0.requireTouchIDForPasskeys = val } }
                ))
                .disabled(!store.bitwardenSettings.isEnabled)

                Toggle("新しいパスワードの保存を提案", isOn: Binding(
                    get: { store.bitwardenSettings.promptToSavePasswords },
                    set: { val in store.updateBitwardenSettings { $0.promptToSavePasswords = val } }
                ))
                .disabled(!store.bitwardenSettings.isEnabled)

                Toggle("セッションをキーチェーンに保存（Touch ID 解除を有効化）", isOn: Binding(
                    get: { store.bitwardenSettings.rememberSessionInKeychain },
                    set: { val in store.updateBitwardenSettings { $0.rememberSessionInKeychain = val } }
                ))
                .disabled(!store.bitwardenSettings.isEnabled)
            }

            Section("サーバーとカスタム CLI パス（Vaultwarden 対応）") {
                HStack {
                    TextField("https://vault.bitwarden.com", text: $serverInput)
                        .textFieldStyle(.roundedBorder)
                    Button("適用") {
                        Task { await store.configureBitwardenServer(serverInput) }
                    }
                    .disabled(serverInput.isEmpty || store.isBitwardenBusy)
                }

                TextField("カスタム `bw` パス（任意）", text: Binding(
                    get: { store.bitwardenSettings.cliPath },
                    set: { val in store.updateBitwardenSettings { $0.cliPath = val } }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            serverInput = store.bitwardenSettings.serverURL
            Task { await store.refreshBitwardenStatus() }
        }
    }

    private var statusSummary: String {
        if store.resolvedBitwardenCLIPath == nil { return "CLI 未検出" }
        if store.isBitwardenUnlocked { return "ロック解除済み" }
        switch store.bitwardenStatus?.status.lowercased() {
        case "unauthenticated": return "未ログイン"
        case "locked": return "ロック中"
        case "unlocked": return "ロック解除済み"
        default: return "ロック中"
        }
    }

    private func unlockWithInput() {
        let pw = masterPassword
        masterPassword = ""
        guard !pw.isEmpty else { return }
        Task { await store.unlockBitwarden(masterPassword: pw) }
    }
}
