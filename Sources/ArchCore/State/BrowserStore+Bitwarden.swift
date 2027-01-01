import AppKit
import Foundation

extension BrowserStore {
    // MARK: - Bitwarden Sync, Autofill & WebAuthn Passkey Bridge

    public var resolvedBitwardenCLIPath: String? {
        BitwardenBridge.resolveCLIPath(customPath: bitwardenSettings.cliPath)
    }

    public func refreshBitwardenKeychainState() {
        hasStoredBitwardenKeychainSession = BitwardenKeychain.hasSavedUnlockCredentials
    }

    public var matchingBitwardenItemsForActiveSite: [BitwardenVaultItem] {
        guard isBitwardenUnlocked else { return [] }
        return bitwardenItems.filter { $0.matchesHost(activeHost) }
    }

    public func matchingPasskeys(for request: WebAuthnGetRequest) -> [BitwardenFido2Credential] {
        let rp = request.rpId.lowercased()
        let allowSet = Set(request.allowCredentialIDs)
        var results: [BitwardenFido2Credential] = []
        for item in bitwardenItems {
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

    public func updateBitwardenSettings(_ mutate: (inout BitwardenSettings) -> Void) {
        mutate(&bitwardenSettings)
        if !bitwardenSettings.rememberSessionInKeychain {
            BitwardenKeychain.deleteAll()
            refreshBitwardenKeychainState()
        }
        refreshUserScriptsInAllTabs()
        scheduleSave()
    }

    public func refreshBitwardenStatus() async {
        guard bitwardenSettings.isEnabled, let cli = resolvedBitwardenCLIPath else {
            bitwardenStatus = nil
            isBitwardenUnlocked = false
            return
        }
        do {
            let st = try await BitwardenBridge.status(cliPath: cli, session: bitwardenSessionToken)
            bitwardenStatus = st
            isBitwardenUnlocked = (st.status == "unlocked" && bitwardenSessionToken != nil)
            bitwardenErrorMessage = nil
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func configureBitwardenServer(_ url: String) async {
        updateBitwardenSettings { $0.serverURL = url }
        guard let cli = resolvedBitwardenCLIPath else { return }
        isBitwardenBusy = true
        defer { isBitwardenBusy = false }
        do {
            try await BitwardenBridge.configureServer(cliPath: cli, serverURL: url)
            await refreshBitwardenStatus()
            showToast("Updated Bitwarden server")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func unlockBitwarden(masterPassword: String) async {
        guard let cli = resolvedBitwardenCLIPath else {
            bitwardenErrorMessage = BitwardenError.cliNotFound.localizedDescription
            return
        }
        isBitwardenBusy = true
        bitwardenErrorMessage = nil
        defer { isBitwardenBusy = false }
        do {
            let session = try await BitwardenBridge.unlock(cliPath: cli, masterPassword: masterPassword)
            bitwardenSessionToken = session
            if bitwardenSettings.rememberSessionInKeychain {
                BitwardenKeychain.saveSession(session)
                BitwardenKeychain.saveMasterPassword(masterPassword)
                refreshBitwardenKeychainState()
            }
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            bitwardenItems = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            isBitwardenUnlocked = true
            await refreshBitwardenStatus()
            showToast("Bitwarden unlocked (\(bitwardenItems.count) logins)")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func unlockBitwardenWithTouchID(reopenSiteControlOnPasswords: Bool = false) async {
        guard let cli = resolvedBitwardenCLIPath else {
            bitwardenErrorMessage = BitwardenError.cliNotFound.localizedDescription
            return
        }
        refreshBitwardenKeychainState()
        guard hasStoredBitwardenKeychainSession else {
            bitwardenErrorMessage = "初回のみマスターパスワードでアンロックすると、次回から Touch ID で開けます。"
            return
        }
        let shouldRestorePopover = reopenSiteControlOnPasswords || isSiteControlPresented
        let targetTab: SiteControlTab = reopenSiteControlOnPasswords ? .passwords : siteControlActiveTab

        // Explicitly close the SwiftUI popover BEFORE launching the system Touch ID dialog
        // so its `isPresented` state transitions cleanly `false -> true` when we restore it afterwards.
        if isSiteControlPresented {
            isSiteControlPresented = false
        }

        isBitwardenBusy = true
        bitwardenErrorMessage = nil
        defer { isBitwardenBusy = false }
        do {
            try await BitwardenKeychain.authenticateWithBiometrics(reason: "Unlock Bitwarden Vault in Arch")

            // 1. Try existing BW_SESSION first (fastest path)
            var activeSession: String?
            if let savedSession = BitwardenKeychain.loadSession(), !savedSession.isEmpty {
                let st = try? await BitwardenBridge.status(cliPath: cli, session: savedSession)
                if st?.status == "unlocked" {
                    activeSession = savedSession
                    bitwardenStatus = st
                }
            }

            // 2. If session expired or bw was locked, transparently re-unlock via Touch ID-protected master password
            if activeSession == nil, let savedMaster = BitwardenKeychain.loadMasterPassword(), !savedMaster.isEmpty {
                let refreshed = try await BitwardenBridge.unlock(cliPath: cli, masterPassword: savedMaster)
                BitwardenKeychain.saveSession(refreshed)
                refreshBitwardenKeychainState()
                activeSession = refreshed
            }

            guard let session = activeSession else {
                bitwardenErrorMessage = "保存済みセッションが無効になりました。マスターパスワードで一度アンロックしてください。"
                return
            }

            bitwardenSessionToken = session
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            bitwardenItems = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            isBitwardenUnlocked = true
            await refreshBitwardenStatus()
            showToast("Bitwarden unlocked with Touch ID")

            // Restore the Site Control popover cleanly on the Passwords tab after Touch ID finishes.
            if shouldRestorePopover {
                siteControlActiveTab = targetTab
                isSiteControlPresented = false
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
                    isSiteControlPresented = true
                }
            }
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func syncBitwarden() async {
        guard let cli = resolvedBitwardenCLIPath, let session = bitwardenSessionToken else {
            bitwardenErrorMessage = BitwardenError.notUnlocked.localizedDescription
            return
        }
        isBitwardenBusy = true
        bitwardenErrorMessage = nil
        defer { isBitwardenBusy = false }
        do {
            try await BitwardenBridge.sync(cliPath: cli, session: session)
            bitwardenItems = try await BitwardenBridge.listLoginItems(cliPath: cli, session: session)
            await refreshBitwardenStatus()
            showToast("Synced Bitwarden (\(bitwardenItems.count) logins)")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func lockBitwarden() async {
        bitwardenSessionToken = nil
        bitwardenItems = []
        isBitwardenUnlocked = false
        bitwardenErrorMessage = nil
        pendingSavePasswordPrompt = nil
        showToast("Bitwarden locked (Touch ID ready)")
    }

    public func forgetBitwardenTouchIDCredentials() async {
        bitwardenSessionToken = nil
        bitwardenItems = []
        isBitwardenUnlocked = false
        bitwardenErrorMessage = nil
        BitwardenKeychain.deleteAll()
        refreshBitwardenKeychainState()
        if let cli = resolvedBitwardenCLIPath {
            await BitwardenBridge.lock(cliPath: cli)
            await refreshBitwardenStatus()
        }
        showToast("Cleared saved Bitwarden Touch ID credentials")
    }

    public func autofillBitwardenItem(_ item: BitwardenVaultItem) {
        guard let managed = activeManagedTab, let login = item.login else { return }
        managed.fillCredentials(
            username: login.username ?? "",
            password: login.password ?? "",
            onHost: managed.webView.url?.host ?? ""
        )
        showToast("Filled credentials for \(item.name)")
    }

    public func copyBitwardenUsername(for item: BitwardenVaultItem) {
        guard let username = item.login?.username, !username.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(username, forType: .string)
        showToast("Copied username")
    }

    public func copyBitwardenPassword(for item: BitwardenVaultItem) {
        guard let password = item.login?.password, !password.isEmpty else { return }
        SecureClipboard.copySecret(password, clearAfterSeconds: 20)
        showToast("Copied •••••••• (auto-clears in 20s)")
    }

    public func copyBitwardenTOTP(for item: BitwardenVaultItem) {
        guard let secret = item.login?.totp, let code = TOTPGenerator.generate(from: secret) else { return }
        SecureClipboard.copySecret(code.digits, clearAfterSeconds: 20)
        showToast("Copied TOTP •••••• (auto-clears in 20s)")
    }

    internal func handleWebAuthnCreate(_ req: WebAuthnCreateRequest) {
        guard bitwardenSettings.isEnabled, bitwardenSettings.enablePasskeyBridge else {
            managedTabs[req.tabID]?.resolveWebAuthnRequest(requestId: req.id, resultJSON: #"{"fallback":true}"#)
            return
        }
        presentWebAuthnPrompt(.create(req))
    }

    internal func handleWebAuthnGet(_ req: WebAuthnGetRequest) {
        guard bitwardenSettings.isEnabled, bitwardenSettings.enablePasskeyBridge else {
            managedTabs[req.tabID]?.resolveWebAuthnRequest(requestId: req.id, resultJSON: #"{"fallback":true}"#)
            return
        }
        presentWebAuthnPrompt(.get(req))
    }

    /// 確認中に次の依頼が来たら、前の依頼を断ってから差し替える。返答のない依頼を残さないため。
    private func presentWebAuthnPrompt(_ prompt: PendingWebAuthnPrompt) {
        cancelWebAuthnPrompt()
        bitwardenErrorMessage = nil
        pendingWebAuthnPrompt = prompt
    }

    /// 依頼元のページが移動した、またはタブが閉じたときに確認画面を残さない。
    internal func dismissWebAuthnPrompt(forTab tabID: UUID) {
        if pendingWebAuthnPrompt?.tabID == tabID { cancelWebAuthnPrompt() }
    }

    /// 本人確認を待つ間に、確認中の依頼が別のものへ替わっていないか。
    private func isStillPending(_ id: String, tabID: UUID) -> Bool {
        pendingWebAuthnPrompt?.id == id && pendingWebAuthnPrompt?.tabID == tabID
    }

    public func approveWebAuthnGet(credential: BitwardenFido2Credential) async {
        guard case .get(let req) = pendingWebAuthnPrompt else { return }
        do {
            if bitwardenSettings.requireTouchIDForPasskeys {
                try await BitwardenKeychain.authenticateWithBiometrics(
                    reason: "Sign in to \(req.rpId) with Bitwarden Passkey (\(credential.displayAccount))"
                )
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            let result = try WebAuthnBridge.signAssertion(
                for: req, credential: credential, userVerified: bitwardenSettings.requireTouchIDForPasskeys
            )
            pendingWebAuthnPrompt = nil
            managedTabs[req.tabID]?.resolveWebAuthnRequest(
                requestId: req.id,
                resultJSON: "{\"payload\":\(result.responsePayloadJSON)}"
            )
            showToast("Signed in with Bitwarden Passkey")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func approveWebAuthnCreate() async {
        guard case .create(let req) = pendingWebAuthnPrompt else { return }
        guard let cli = resolvedBitwardenCLIPath, let session = bitwardenSessionToken, isBitwardenUnlocked else {
            bitwardenErrorMessage = BitwardenError.notUnlocked.localizedDescription
            return
        }
        isBitwardenBusy = true
        bitwardenErrorMessage = nil
        defer { isBitwardenBusy = false }
        do {
            if bitwardenSettings.requireTouchIDForPasskeys {
                try await BitwardenKeychain.authenticateWithBiometrics(
                    reason: "Create and save Passkey for \(req.rpId) in Bitwarden"
                )
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            let reg = try WebAuthnBridge.createPasskey(
                for: req, userVerified: bitwardenSettings.requireTouchIDForPasskeys
            )
            let existing = bitwardenItems.first { item in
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
            if let idx = bitwardenItems.firstIndex(where: { $0.id == savedItem.id }) {
                bitwardenItems[idx] = savedItem
            } else {
                bitwardenItems.insert(savedItem, at: 0)
            }
            guard isStillPending(req.id, tabID: req.tabID) else { return }
            pendingWebAuthnPrompt = nil
            managedTabs[req.tabID]?.resolveWebAuthnRequest(
                requestId: req.id,
                resultJSON: "{\"payload\":\(reg.responsePayloadJSON)}"
            )
            showToast("Saved new Passkey to Bitwarden")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
        }
    }

    public func fallbackWebAuthnToSystem() {
        guard let prompt = pendingWebAuthnPrompt else { return }
        pendingWebAuthnPrompt = nil
        managedTabs[prompt.tabID]?.resolveWebAuthnRequest(requestId: prompt.id, resultJSON: #"{"fallback":true}"#)
    }

    public func cancelWebAuthnPrompt() {
        guard let prompt = pendingWebAuthnPrompt else { return }
        pendingWebAuthnPrompt = nil
        managedTabs[prompt.tabID]?.resolveWebAuthnRequest(
            requestId: prompt.id,
            resultJSON: #"{"error":"The operation was cancelled by the user.","errorName":"NotAllowedError"}"#
        )
    }

    internal func handleCredentialsSubmitted(url: String, host: String, title: String, username: String, password: String) {
        guard bitwardenSettings.isEnabled,
              bitwardenSettings.promptToSavePasswords,
              isBitwardenUnlocked else { return }

        let alreadySaved = bitwardenItems.contains { item in
            item.matchesHost(host)
                && (item.login?.password == password)
                && (username.isEmpty || item.login?.username?.lowercased() == username.lowercased())
        }
        guard !alreadySaved else { return }

        pendingSavePasswordPrompt = PendingSavePasswordPrompt(
            urlString: url,
            host: host,
            title: title,
            username: username,
            password: password
        )
    }

    public func confirmSavePasswordToBitwarden() async {
        guard let prompt = pendingSavePasswordPrompt,
              let cli = resolvedBitwardenCLIPath,
              let session = bitwardenSessionToken else {
            pendingSavePasswordPrompt = nil
            return
        }
        isBitwardenBusy = true
        defer { isBitwardenBusy = false }
        do {
            let item = try await BitwardenBridge.createPasswordItem(
                cliPath: cli,
                session: session,
                name: prompt.host,
                urlString: prompt.urlString,
                username: prompt.username,
                password: prompt.password
            )
            bitwardenItems.insert(item, at: 0)
            pendingSavePasswordPrompt = nil
            showToast("Saved login for \(prompt.host) to Bitwarden")
        } catch {
            bitwardenErrorMessage = error.localizedDescription
            showToast("Failed to save login to Bitwarden")
        }
    }

    public func dismissSavePasswordPrompt() {
        pendingSavePasswordPrompt = nil
    }
}
