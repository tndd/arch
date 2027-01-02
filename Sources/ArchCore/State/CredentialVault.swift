import AppKit
import Foundation
import Observation

/// 保管庫がブラウザ本体に頼むこと。保管庫はタブやスペースの構成を知らない。
@MainActor
internal protocol CredentialVaultHost: ToastPresenting {
    var activeHost: String? { get }
    var activeManagedTab: ManagedWebTab? { get }
    var managedTabs: [UUID: ManagedWebTab] { get }
    var isSiteControlPresented: Bool { get set }
    var siteControlActiveTab: SiteControlTab { get set }
    func refreshUserScriptsInAllTabs()
    func scheduleSave()
}

extension BrowserStore: CredentialVaultHost {}

/// Bitwarden の保管庫。解錠の状態・項目・パスキーと保存の確認待ちを持つ。設定以外は保存しない。
@MainActor
@Observable
public final class CredentialVault {
    public internal(set) var settings: BitwardenSettings
    public internal(set) var status: BitwardenCLIStatus?
    public internal(set) var items: [BitwardenVaultItem] = []
    public internal(set) var isUnlocked = false
    public internal(set) var isBusy = false
    public internal(set) var errorMessage: String?
    public internal(set) var hasStoredSession = UnlockSecretStore.live.hasSecrets
    public internal(set) var webAuthnPrompt: PendingWebAuthnPrompt?
    public internal(set) var savePasswordPrompt: PendingSavePasswordPrompt?

    @ObservationIgnored private var sessionToken: String?
    @ObservationIgnored private let secretStore = UnlockSecretStore.live
    @ObservationIgnored internal weak var host: (any CredentialVaultHost)?

    internal init(settings: BitwardenSettings) {
        self.settings = settings
    }

    // MARK: - Bitwarden Sync, Autofill & WebAuthn Passkey Bridge

    public var cliPath: String? {
        BitwardenBridge.resolveCLIPath(customPath: settings.cliPath)
    }

    public func refreshKeychainState() {
        hasStoredSession = secretStore.hasSecrets
    }

    public var itemsForActiveSite: [BitwardenVaultItem] {
        guard isUnlocked else { return [] }
        return items.filter { $0.matchesHost(host?.activeHost) }
    }

    public func matchingPasskeys(for request: WebAuthnGetRequest) -> [BitwardenFido2Credential] {
        let rp = request.rpId.lowercased()
        let allowSet = Set(request.allowCredentialIDs)
        var results: [BitwardenFido2Credential] = []
        for item in items {
            for cred in item.passkeys {
                // 鍵は登録時と完全に同じ rpId にだけ提示する（WebAuthn の規定）。
                guard cred.rpId.lowercased() == rp else { continue }
                if !allowSet.isEmpty {
                    if allowSet.contains(cred.credentialIDBase64URL) || allowSet.contains(cred.credentialId) {
                        results.append(cred)
                    }
                } else {
                    results.append(cred)
                }
            }
        }
        return results
    }

    public func updateSettings(_ mutate: (inout BitwardenSettings) -> Void) {
        mutate(&settings)
        if !settings.rememberSessionInKeychain {
            do { try secretStore.deleteAll() }
            catch { errorMessage = error.localizedDescription }
            refreshKeychainState()
        }
        host?.refreshUserScriptsInAllTabs()
        host?.scheduleSave()
    }

    public func refreshStatus() async {
        guard settings.isEnabled, let cli = cliPath else {
            status = nil
            isUnlocked = false
            return
        }
        do {
            let st = try await BitwardenBridge.status(cliPath: cli, session: sessionToken)
            status = st
            isUnlocked = (st.status == "unlocked" && sessionToken != nil)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func configureServer(_ url: String) async {
        updateSettings { $0.serverURL = url }
        guard let cli = cliPath else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await BitwardenBridge.configureServer(cliPath: cli, serverURL: url)
            await refreshStatus()
            host?.presentToast(L10n.tr("Bitwarden のサーバーを更新しました"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func unlock(masterPassword: String) async {
        guard let cli = cliPath else {
            errorMessage = BitwardenError.cliNotFound.localizedDescription
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let session = try await BitwardenBridge.unlock(cliPath: cli, masterPassword: masterPassword)
            sessionToken = session
            if settings.rememberSessionInKeychain {
                rememberForTouchID(UnlockSecrets(session: session, masterPassword: masterPassword))
            }
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            items = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            isUnlocked = true
            await refreshStatus()
            host?.presentToast(L10n.tr("Bitwarden のロックを解除しました（\(items.count) 件）"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 封じられないときは保存しない。平文では残さず、次回はマスターパスワードを求める。
    private func rememberForTouchID(_ secrets: UnlockSecrets) {
        do {
            try secretStore.save(secrets)
        } catch {
            errorMessage = error.localizedDescription
            host?.presentToast(error.localizedDescription)
        }
        refreshKeychainState()
    }

    public func unlockWithTouchID(reopenSiteControlOnPasswords: Bool = false) async {
        guard let cli = cliPath else {
            errorMessage = BitwardenError.cliNotFound.localizedDescription
            return
        }
        refreshKeychainState()
        guard hasStoredSession else {
            errorMessage = L10n.tr("初回のみマスターパスワードでアンロックすると、次回から Touch ID で開けます。")
            return
        }
        let shouldRestorePopover = reopenSiteControlOnPasswords || host?.isSiteControlPresented == true
        let targetTab: SiteControlTab = reopenSiteControlOnPasswords ? .passwords : host?.siteControlActiveTab ?? .passwords

        // Explicitly close the SwiftUI popover BEFORE launching the system Touch ID dialog
        // so its `isPresented` state transitions cleanly `false -> true` when we restore it afterwards.
        if host?.isSiteControlPresented == true {
            host?.isSiteControlPresented = false
        }

        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let saved = try await secretStore.unlock(reason: L10n.tr("Bitwarden の保管庫のロックを解除"))

            // 1. Try existing BW_SESSION first (fastest path)
            var activeSession: String?
            if let savedSession = saved?.session, !savedSession.isEmpty {
                let st = try? await BitwardenBridge.status(cliPath: cli, session: savedSession)
                if st?.status == "unlocked" {
                    activeSession = savedSession
                    status = st
                }
            }

            // 2. If session expired or bw was locked, transparently re-unlock via Touch ID-protected master password
            if activeSession == nil, let savedMaster = saved?.masterPassword, !savedMaster.isEmpty {
                let refreshed = try await BitwardenBridge.unlock(cliPath: cli, masterPassword: savedMaster)
                if settings.rememberSessionInKeychain {
                    rememberForTouchID(UnlockSecrets(session: refreshed, masterPassword: savedMaster))
                }
                activeSession = refreshed
            }

            guard let session = activeSession else {
                errorMessage = L10n.tr("保存済みセッションが無効になりました。マスターパスワードで一度アンロックしてください。")
                return
            }

            sessionToken = session
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            items = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            isUnlocked = true
            await refreshStatus()
            host?.presentToast(L10n.tr("Touch ID で Bitwarden のロックを解除しました"))

            // Restore the Site Control popover cleanly on the Passwords tab after Touch ID finishes.
            if shouldRestorePopover {
                host?.siteControlActiveTab = targetTab
                host?.isSiteControlPresented = false
                NSApp.activate(ignoringOtherApps: true)
                if let mainWindow = NSApp.windows.first(where: { $0.isVisible && !$0.isMiniaturized && !($0 is NSPanel) }) {
                    mainWindow.ignoresMouseEvents = false
                    mainWindow.makeKeyAndOrderFront(nil)
                }
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(70))
                    if NSApp.isActive { break }
                }
                if NSApp.isActive {
                    try? await Task.sleep(for: .milliseconds(60))
                    host?.isSiteControlPresented = true
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func sync() async {
        guard let cli = cliPath, let session = sessionToken else {
            errorMessage = BitwardenError.notUnlocked.localizedDescription
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            items = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            await refreshStatus()
            host?.presentToast(L10n.tr("Bitwarden を同期しました（\(items.count) 件）"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func lock() async {
        sessionToken = nil
        items = []
        isUnlocked = false
        errorMessage = nil
        savePasswordPrompt = nil
        host?.presentToast(L10n.tr("Bitwarden をロックしました"))
    }

    public func forgetTouchIDCredentials() async {
        sessionToken = nil
        items = []
        isUnlocked = false
        errorMessage = nil
        var deletionError: Error?
        do { try secretStore.deleteAll() }
        catch { deletionError = error }
        refreshKeychainState()
        if let cli = cliPath {
            await BitwardenBridge.lock(cliPath: cli)
            await refreshStatus()
        }
        if let deletionError {
            errorMessage = deletionError.localizedDescription
            return
        }
        host?.presentToast(L10n.tr("保存済みの Touch ID 情報を削除しました"))
    }

    public func autofill(_ item: BitwardenVaultItem) {
        guard let managed = host?.activeManagedTab, let login = item.login else { return }
        guard CredentialFillPolicy.allows(managed.webView.url) else {
            host?.presentToast(L10n.tr("暗号化されていないページには入力しません"))
            return
        }
        managed.fillCredentials(
            username: login.username ?? "",
            password: login.password ?? "",
            onHost: managed.webView.url?.host ?? ""
        )
        host?.presentToast(L10n.tr("「\(item.name)」の情報を入力しました"))
    }

    public func copyUsername(for item: BitwardenVaultItem) {
        guard let username = item.login?.username, !username.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(username, forType: .string)
        host?.presentToast(L10n.tr("ユーザー名をコピーしました"))
    }

    public func copyPassword(for item: BitwardenVaultItem) {
        guard let password = item.login?.password, !password.isEmpty else { return }
        SecureClipboard.copySecret(password, clearAfterSeconds: 20)
        host?.presentToast(L10n.tr("パスワードをコピーしました（20 秒後に消去）"))
    }

    public func copyTOTP(for item: BitwardenVaultItem) {
        guard let secret = item.login?.totp, let code = TOTPGenerator.generate(from: secret) else { return }
        SecureClipboard.copySecret(code.digits, clearAfterSeconds: 20)
        host?.presentToast(L10n.tr("TOTP コードをコピーしました（20 秒後に消去）"))
    }

    internal func handleWebAuthnCreate(_ req: WebAuthnCreateRequest) {
        guard settings.isEnabled, settings.enablePasskeyBridge else {
            host?.managedTabs[req.tabID]?.resolveWebAuthnRequest(requestId: req.id, resultJSON: #"{"fallback":true}"#)
            return
        }
        presentWebAuthnPrompt(.create(req))
    }

    internal func handleWebAuthnGet(_ req: WebAuthnGetRequest) {
        guard settings.isEnabled, settings.enablePasskeyBridge else {
            host?.managedTabs[req.tabID]?.resolveWebAuthnRequest(requestId: req.id, resultJSON: #"{"fallback":true}"#)
            return
        }
        presentWebAuthnPrompt(.get(req))
    }

    /// 確認中に次の依頼が来たら、前の依頼を断ってから差し替える。返答のない依頼を残さないため。
    private func presentWebAuthnPrompt(_ prompt: PendingWebAuthnPrompt) {
        cancelWebAuthnPrompt()
        errorMessage = nil
        webAuthnPrompt = prompt
    }

    /// 依頼元のページが移動した、またはタブが閉じたときに確認画面を残さない。
    internal func dismissWebAuthnPrompt(forTab tabID: UUID) {
        if webAuthnPrompt?.tabID == tabID { cancelWebAuthnPrompt() }
    }

    /// 本人確認を待つ間に、確認中の依頼が別のものへ替わっていないか。
    private func isStillPending(_ id: String, tabID: UUID) -> Bool {
        webAuthnPrompt?.id == id && webAuthnPrompt?.tabID == tabID
    }

    public func approveWebAuthnGet(credential: BitwardenFido2Credential) async {
        guard case .get(let req) = webAuthnPrompt else { return }
        do {
            if settings.requireTouchIDForPasskeys {
                try await BitwardenKeychain.authenticateWithBiometrics(
                    reason: L10n.tr("\(req.rpId) にパスキーでサインイン（\(credential.displayAccount)）")
                )
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            let result = try WebAuthnBridge.signAssertion(
                for: req, credential: credential, userVerified: settings.requireTouchIDForPasskeys
            )
            webAuthnPrompt = nil
            host?.managedTabs[req.tabID]?.resolveWebAuthnRequest(
                requestId: req.id,
                resultJSON: "{\"payload\":\(result.responsePayloadJSON)}"
            )
            host?.presentToast(L10n.tr("Bitwarden のパスキーでサインインしました"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func approveWebAuthnCreate() async {
        guard case .create(let req) = webAuthnPrompt else { return }
        guard let cli = cliPath, let session = sessionToken, isUnlocked else {
            errorMessage = BitwardenError.notUnlocked.localizedDescription
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            if settings.requireTouchIDForPasskeys {
                try await BitwardenKeychain.authenticateWithBiometrics(
                    reason: L10n.tr("\(req.rpId) のパスキーを作成して Bitwarden に保存")
                )
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            let reg = try WebAuthnBridge.createPasskey(
                for: req, userVerified: settings.requireTouchIDForPasskeys
            )
            let existing = items.first { item in
                item.matchesHost(req.rpId)
                    && (req.userName.isEmpty || (item.login?.username?.lowercased() == req.userName.lowercased()))
            }
            let savedItem = try await BitwardenBridge.savePasskey(
                cliPath: cli,
                session: session,
                credential: reg.bitwardenCredential,
                origin: req.origin,
                existingItem: existing
            )
            if let idx = items.firstIndex(where: { $0.id == savedItem.id }) {
                items[idx] = savedItem
            } else {
                items.insert(savedItem, at: 0)
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            webAuthnPrompt = nil
            host?.managedTabs[req.tabID]?.resolveWebAuthnRequest(
                requestId: req.id,
                resultJSON: "{\"payload\":\(reg.responsePayloadJSON)}"
            )
            host?.presentToast(L10n.tr("新しいパスキーを Bitwarden に保存しました"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func fallbackWebAuthnToSystem() {
        guard let prompt = webAuthnPrompt else { return }
        webAuthnPrompt = nil
        host?.managedTabs[prompt.tabID]?.resolveWebAuthnRequest(requestId: prompt.id, resultJSON: #"{"fallback":true}"#)
    }

    public func cancelWebAuthnPrompt() {
        guard let prompt = webAuthnPrompt else { return }
        webAuthnPrompt = nil
        host?.managedTabs[prompt.tabID]?.resolveWebAuthnRequest(
            requestId: prompt.id,
            resultJSON: #"{"error":"The operation was cancelled by the user.","errorName":"NotAllowedError"}"#
        )
    }

    internal func handleCredentialsSubmitted(url: String, host siteHost: String, title: String, username: String, password: String) {
        guard settings.isEnabled,
              settings.promptToSavePasswords,
              isUnlocked else { return }

        let alreadySaved = items.contains { item in
            item.matchesHost(siteHost)
                && (item.login?.password == password)
                && (username.isEmpty || item.login?.username?.lowercased() == username.lowercased())
        }
        guard !alreadySaved else { return }

        savePasswordPrompt = PendingSavePasswordPrompt(
            urlString: url,
            host: siteHost,
            title: title,
            username: username,
            password: password
        )
    }

    public func confirmSavePassword() async {
        guard let prompt = savePasswordPrompt,
              let cli = cliPath,
              let session = sessionToken else {
            savePasswordPrompt = nil
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let item = try await BitwardenBridge.createPasswordItem(
                cliPath: cli,
                session: session,
                name: prompt.host,
                urlString: prompt.urlString,
                username: prompt.username,
                password: prompt.password
            )
            items.insert(item, at: 0)
            savePasswordPrompt = nil
            host?.presentToast(L10n.tr("\(prompt.host) のログインを Bitwarden に保存しました"))
        } catch {
            errorMessage = error.localizedDescription
            host?.presentToast(L10n.tr("Bitwarden に保存できませんでした"))
        }
    }

    public func dismissSavePasswordPrompt() {
        savePasswordPrompt = nil
    }
}
