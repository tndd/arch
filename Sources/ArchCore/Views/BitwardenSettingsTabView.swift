import AppKit
import SwiftUI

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
            Section(L10n.tr("Bitwarden CLI と同期状態")) {
                Toggle(L10n.tr("Bitwarden 連携を有効化"), isOn: Binding(
                    get: { store.vault.settings.isEnabled },
                    set: { val in store.vault.updateSettings { $0.isEnabled = val } }
                ))

                if let cliPath = store.vault.cliPath {
                    LabeledContent(L10n.tr("CLI バイナリ"), value: cliPath)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L10n.tr("`bw` CLI がインストールされていません"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        HStack {
                            Text("brew install bitwarden-cli && bw login")
                                .font(.system(size: 11, design: .monospaced))
                            Spacer()
                            Button(L10n.tr("コピー")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("brew install bitwarden-cli && bw login", forType: .string)
                                store.showToast(L10n.tr("Homebrew コマンドをコピーしました"))
                            }
                            .controlSize(.mini)
                        }
                    }
                }

                LabeledContent(L10n.tr("保管庫の状態"), value: statusSummary)
                if let email = store.vault.status?.userEmail, !email.isEmpty {
                    LabeledContent(L10n.tr("アカウント"), value: email)
                }
                if store.vault.isUnlocked {
                    let passkeyCount = store.vault.items.reduce(0) { $0 + $1.passkeys.count }
                    LabeledContent(L10n.tr("同期済みアイテム"), value: L10n.tr("ログイン \(store.vault.items.count) 件 / パスキー \(passkeyCount) 件"))
                }

                HStack {
                    if store.vault.isUnlocked {
                        Button(L10n.tr("今すぐ同期")) {
                            Task { await store.vault.sync() }
                        }
                        .disabled(store.vault.isBusy)
                        Button(L10n.tr("保管庫をロック")) {
                            Task { await store.vault.lock() }
                        }
                    } else if store.vault.cliPath != nil && store.vault.status?.status != "unauthenticated" {
                        if store.vault.hasStoredSession {
                            Button(L10n.tr("Touch ID でロック解除")) {
                                Task { await store.vault.unlockWithTouchID() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.vault.isBusy)
                        }
                        SecureField(L10n.tr("マスターパスワード"), text: $masterPassword)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { unlockWithInput() }
                        Button(L10n.tr("ロック解除")) { unlockWithInput() }
                            .disabled(masterPassword.isEmpty || store.vault.isBusy)
                    }
                    Spacer()
                    if store.vault.hasStoredSession {
                        Button(L10n.tr("Touch ID 情報を削除"), role: .destructive) {
                            Task { await store.vault.forgetTouchIDCredentials() }
                        }
                    }
                    Button(L10n.tr("状態を更新")) {
                        Task { await store.vault.refreshStatus() }
                    }
                }
            }

            Section(L10n.tr("パスキーと自動入力")) {
                Toggle(L10n.tr("Bitwarden 保管庫経由でパスキー（WebAuthn）を使用"), isOn: Binding(
                    get: { store.vault.settings.enablePasskeyBridge },
                    set: { val in store.vault.updateSettings { $0.enablePasskeyBridge = val } }
                ))
                .disabled(!store.vault.settings.isEnabled)

                Toggle(L10n.tr("パスキーでのログイン／作成前に Touch ID を要求"), isOn: Binding(
                    get: { store.vault.settings.requireTouchIDForPasskeys },
                    set: { val in store.vault.updateSettings { $0.requireTouchIDForPasskeys = val } }
                ))
                .disabled(!store.vault.settings.isEnabled)

                Toggle(L10n.tr("新しいパスワードの保存を提案"), isOn: Binding(
                    get: { store.vault.settings.promptToSavePasswords },
                    set: { val in store.vault.updateSettings { $0.promptToSavePasswords = val } }
                ))
                .disabled(!store.vault.settings.isEnabled)

                Toggle(L10n.tr("セッションをキーチェーンに保存（Touch ID 解除を有効化）"), isOn: Binding(
                    get: { store.vault.settings.rememberSessionInKeychain },
                    set: { val in store.vault.updateSettings { $0.rememberSessionInKeychain = val } }
                ))
                .disabled(!store.vault.settings.isEnabled)
            }

            Section(L10n.tr("サーバーとカスタム CLI パス（Vaultwarden 対応）")) {
                HStack {
                    TextField("https://vault.bitwarden.com", text: $serverInput)
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.tr("適用")) {
                        Task { await store.vault.configureServer(serverInput) }
                    }
                    .disabled(serverInput.isEmpty || store.vault.isBusy)
                }

                TextField(L10n.tr("カスタム `bw` パス（任意）"), text: Binding(
                    get: { store.vault.settings.cliPath },
                    set: { val in store.vault.updateSettings { $0.cliPath = val } }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            serverInput = store.vault.settings.serverURL
            Task { await store.vault.refreshStatus() }
        }
    }

    private var statusSummary: String {
        if store.vault.cliPath == nil { return L10n.tr("CLI 未検出") }
        if store.vault.isUnlocked { return L10n.tr("ロック解除済み") }
        switch store.vault.status?.status.lowercased() {
        case "unauthenticated": return L10n.tr("未ログイン")
        case "locked": return L10n.tr("ロック中")
        case "unlocked": return L10n.tr("ロック解除済み")
        default: return L10n.tr("ロック中")
        }
    }

    private func unlockWithInput() {
        let pw = masterPassword
        masterPassword = ""
        guard !pw.isEmpty else { return }
        Task { await store.vault.unlock(masterPassword: pw) }
    }
}
