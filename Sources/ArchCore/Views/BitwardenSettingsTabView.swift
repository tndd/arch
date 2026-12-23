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
