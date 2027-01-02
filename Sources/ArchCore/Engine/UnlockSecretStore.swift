import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// 保管庫を開け直すための秘密。
internal struct UnlockSecrets: Codable, Equatable, Sendable {
    var session: String?
    var masterPassword: String?
}

/// Secure Enclave の鍵で封じた秘密。
///
/// 復号には、この Mac の Secure Enclave が本人確認を終えて鍵を使わせる必要がある。
/// アプリ側の判定を飛ばしても、保存データを丸ごと写しても、中身は読めない。
internal struct SealedSecrets: Codable, Sendable {
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private static let info = Data("dev.arch.browser.bitwarden.unlock.v1".utf8)

    /// Secure Enclave の外では使えない、鍵の参照データ。
    private let key: Data
    private let encapsulatedKey: Data
    private let ciphertext: Data

    /// 指紋が使える Mac では、登録済みの指紋だけを認める。指紋を追加・変更すると鍵は無効になる。
    /// 指紋のない Mac では、ログインパスワードでの確認を認める。
    static func accessFlags() -> SecAccessControlCreateFlags {
        let hasBiometrics = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return [.privateKeyUsage, hasBiometrics ? .biometryCurrentSet : .userPresence]
    }

    /// 封じるのに本人確認はいらない。鍵は毎回作り直す。
    init(_ secrets: UnlockSecrets, flags: SecAccessControlCreateFlags = Self.accessFlags()) throws {
        guard SecureEnclave.isAvailable else {
            throw BitwardenError.touchIDFailed(L10n.tr("この Mac では本人確認を利用できません"))
        }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw error?.takeRetainedValue() ?? BitwardenError.touchIDFailed("SecAccessControl")
        }
        let privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        var sender = try HPKE.Sender(recipientKey: privateKey.publicKey, ciphersuite: Self.suite, info: Self.info)
        ciphertext = try sender.seal(JSONEncoder().encode(secrets))
        encapsulatedKey = sender.encapsulatedKey
        key = privateKey.dataRepresentation
    }

    /// 本人確認の画面が出ている間は戻らない。メインスレッドから呼ばないこと。
    func open(context: LAContext) throws -> UnlockSecrets {
        let privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: key, authenticationContext: context)
        var recipient = try HPKE.Recipient(
            privateKey: privateKey, ciphersuite: Self.suite, info: Self.info, encapsulatedKey: encapsulatedKey
        )
        return try JSONDecoder().decode(UnlockSecrets.self, from: recipient.open(ciphertext))
    }
}

/// 封じた秘密の置き場所。
internal struct UnlockSecretStore: Sendable {
    static let live = UnlockSecretStore(service: "dev.arch.browser.bitwarden")

    private static let sealedAccount = "bw_sealed_unlock"
    /// 以前の版が、アプリ側の判定だけで守って保存していた項目。
    internal static let legacySessionAccount = "bw_session"
    internal static let legacyMasterAccount = "bw_master_unlock"

    let service: String

    var hasSecrets: Bool {
        [Self.sealedAccount, Self.legacySessionAccount, Self.legacyMasterAccount].contains(where: hasValue)
    }

    /// 封じて保存し、封じていない以前の項目を消す。
    func save(_ secrets: UnlockSecrets) throws {
        do {
            try save(SealedSecrets(secrets))
        } catch {
            // 封じ直せなかった場合も旧形式は残さず、既存の封印済み項目は維持する。
            try deleteLegacy()
            throw error
        }
    }

    func save(_ sealed: SealedSecrets) throws {
        try write(JSONEncoder().encode(sealed), account: Self.sealedAccount)
        try deleteLegacy()
    }

    func loadSealed() -> SealedSecrets? {
        read(account: Self.sealedAccount).flatMap { try? JSONDecoder().decode(SealedSecrets.self, from: $0) }
    }

    func loadLegacy() -> UnlockSecrets? {
        let session = read(account: Self.legacySessionAccount).flatMap { String(data: $0, encoding: .utf8) }
        let master = read(account: Self.legacyMasterAccount).flatMap { String(data: $0, encoding: .utf8) }
        guard session != nil || master != nil else { return nil }
        return UnlockSecrets(session: session, masterPassword: master)
    }

    func deleteAll() throws {
        try delete([Self.legacySessionAccount, Self.legacyMasterAccount, Self.sealedAccount])
    }

    /// 本人確認を求めて秘密を取り出す。保存がなければ nil。
    @MainActor
    func unlock(reason: String) async throws -> UnlockSecrets? {
        if let sealed = loadSealed() {
            // 前回の移行で旧項目の削除だけが失敗した場合に再試行する。
            try deleteLegacy()
            do {
                return try await Task.detached(priority: .userInitiated) {
                    let context = LAContext()
                    context.localizedReason = reason
                    return try sealed.open(context: context)
                }.value
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                throw BitwardenError.touchIDFailed(error.localizedDescription)
            } catch {
                throw BitwardenError.touchIDFailed(
                    L10n.tr("Touch ID で開けませんでした。マスターパスワードで一度アンロックしてください。（\(error.localizedDescription)）")
                )
            }
        }
        guard hasSecrets else { return nil }
        // 以前の版の項目は、確認が済みしだい封じ直す。封じられない Mac でも平文は残さない。
        try await BitwardenKeychain.authenticateWithBiometrics(reason: reason)
        guard let secrets = loadLegacy() else { return nil }
        try save(secrets)
        return secrets
    }

    // MARK: - Keychain

    private func deleteLegacy() throws {
        try delete([Self.legacySessionAccount, Self.legacyMasterAccount])
    }

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// 属性だけを調べ、中身は復号しない。画面の描画中に Keychain の確認が出るのを防ぐ。
    internal func hasValue(account: String) -> Bool {
        var query = query(account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    internal func write(_ data: Data, account: String) throws {
        let match = query(account)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(match as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = match
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    private func read(account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private func delete(_ accounts: [String]) throws {
        var firstError: NSError?
        for account in accounts {
            let status = SecItemDelete(query(account) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound && firstError == nil {
                firstError = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
        if let firstError { throw firstError }
    }
}
