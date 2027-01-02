import AppKit
import SwiftUI

// MARK: - Native Passkey (WebAuthn) Approval Sheet Overlay

public struct PasskeyApprovalOverlayView: View {
    @Bindable public var store: BrowserStore
    @State private var masterPassword: String = ""
    @State private var didAutoTriggerTouchID: Bool = false

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        if let prompt = store.vault.webAuthnPrompt {
            ZStack {
                Color.black.opacity(0.36)
                    .ignoresSafeArea()
                    .onTapGesture {
                        store.vault.cancelWebAuthnPrompt()
                    }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            switch prompt {
                            case .get:
                                Text(L10n.tr("Bitwarden パスキーでサインイン"))
                                    .font(.system(size: 15, weight: .semibold))
                            case .create:
                                Text(L10n.tr("新しいパスキーを Bitwarden に保存"))
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            Text(prompt.rpId)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    if !store.vault.isUnlocked {
                        inlineUnlockSection
                    } else {
                        switch prompt {
                        case .get(let req):
                            getPasskeyBody(req)
                        case .create(let req):
                            createPasskeyBody(req)
                        }
                    }

                    if let err = store.vault.errorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Divider().opacity(0.25)

                    HStack {
                        Button(L10n.tr("システム標準へ切替")) {
                            store.vault.fallbackWebAuthnToSystem()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                        Spacer()

                        Button(L10n.tr("キャンセル")) {
                            store.vault.cancelWebAuthnPrompt()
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
            Text(L10n.tr("Bitwarden Vault がロックされています。アンロックするとパスキーを使用できます。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.vault.hasStoredSession {
                Button {
                    Task { await store.vault.unlockWithTouchID(reopenSiteControlOnPasswords: false) }
                } label: {
                    Label(L10n.tr("Touch ID で Bitwarden をアンロック"), systemImage: "touchid")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.vault.isBusy)
            }

            HStack {
                SecureField(L10n.tr("マスターパスワード"), text: $masterPassword)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let pw = masterPassword
                        masterPassword = ""
                        Task { await store.vault.unlock(masterPassword: pw) }
                    }
                Button(L10n.tr("解錠")) {
                    let pw = masterPassword
                    masterPassword = ""
                    Task { await store.vault.unlock(masterPassword: pw) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(masterPassword.isEmpty || store.vault.isBusy)
            }
        }
        .onAppear {
            guard !didAutoTriggerTouchID,
                  !store.vault.isUnlocked,
                  store.vault.hasStoredSession,
                  !store.vault.isBusy else { return }
            didAutoTriggerTouchID = true
            Task { await store.vault.unlockWithTouchID() }
        }
    }

    @ViewBuilder
    private func getPasskeyBody(_ req: WebAuthnGetRequest) -> some View {
        let matches = store.vault.matchingPasskeys(for: req)
        if matches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Bitwarden に \(req.rpId) 用のパスキーが見つかりません。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Button(L10n.tr("Vault を今すぐ同期")) {
                    Task { await store.vault.sync() }
                }
                .controlSize(.small)
                .disabled(store.vault.isBusy)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(matches) { cred in
                    Button {
                        Task { await store.vault.approveWebAuthnGet(credential: cred) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: store.vault.settings.requireTouchIDForPasskeys ? "touchid" : "key.fill")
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
                            Text(L10n.tr("サインイン"))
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
                LabeledContent(L10n.string("siteControl.overview"), value: req.rpName.isEmpty ? req.rpId : req.rpName)
                LabeledContent(L10n.tr("アカウント"), value: req.userName.isEmpty ? req.userDisplayName : req.userName)
                LabeledContent(L10n.tr("保存先"), value: L10n.tr("Bitwarden Vault (自動同期)"))
            }
            .font(.system(size: 12.5))

            Button {
                Task { await store.vault.approveWebAuthnCreate() }
            } label: {
                HStack {
                    if store.vault.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: store.vault.settings.requireTouchIDForPasskeys ? "touchid" : "key.fill")
                    }
                    Text(L10n.tr("パスキーを作成して Bitwarden に保存"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.vault.isBusy)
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
        if let prompt = store.vault.savePasswordPrompt {
            VStack {
                HStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(L10n.tr("Bitwarden にログインを保存しますか？"))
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
                            Button(L10n.tr("保存しない")) {
                                store.vault.dismissSavePasswordPrompt()
                            }
                            .controlSize(.small)
                            Spacer()
                            Button(L10n.tr("Bitwarden に保存")) {
                                Task { await store.vault.confirmSavePassword() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.vault.isBusy)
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

