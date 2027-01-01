import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import ArchCore

/// 実際の保管庫の項目には触れず、テスト専用の名前で試す。
@Suite("保管庫の秘密の保存", .serialized, .enabled(if: SecureEnclave.isAvailable))
struct UnlockSecretStoreTests {
    private let secrets = UnlockSecrets(session: "session-token", masterPassword: "correct horse")
    private let store = UnlockSecretStore(service: "dev.arch.test.unlock.\(UUID().uuidString)")

    @Test("封じた秘密は、元の値に戻り、保存データには現れない")
    func roundTrip() throws {
        let sealed = try SealedSecrets(secrets, flags: [.privateKeyUsage])
        let data = try JSONEncoder().encode(sealed)
        #expect(data.range(of: Data("correct horse".utf8)) == nil)
        let restored = try JSONDecoder().decode(SealedSecrets.self, from: data)
        #expect(try restored.open(context: LAContext()) == secrets)
    }

    @Test("本人確認なしでは、鍵の参照データを持っていても開けない")
    func requiresUserPresence() throws {
        let sealed = try SealedSecrets(secrets, flags: [.privateKeyUsage, .userPresence])
        let context = LAContext()
        context.interactionNotAllowed = true
        #expect(throws: (any Error).self) { try sealed.open(context: context) }
    }

    @Test("保存すると以前の平文の項目が消え、削除で何も残らない")
    func savingRemovesLegacyItems() throws {
        defer { try? store.deleteAll() }
        try store.write(Data("old".utf8), account: UnlockSecretStore.legacySessionAccount)
        try store.write(Data("old-master".utf8), account: UnlockSecretStore.legacyMasterAccount)
        #expect(store.loadLegacy() == UnlockSecrets(session: "old", masterPassword: "old-master"))

        try store.save(SealedSecrets(secrets, flags: [.privateKeyUsage]))
        #expect(store.loadLegacy() == nil)
        #expect(try store.loadSealed()?.open(context: LAContext()) == secrets)

        let refreshed = UnlockSecrets(session: "updated", masterPassword: secrets.masterPassword)
        try store.save(SealedSecrets(refreshed, flags: [.privateKeyUsage]))
        #expect(try store.loadSealed()?.open(context: LAContext()) == refreshed)

        try store.deleteAll()
        try store.deleteAll()
        #expect(!store.hasSecrets)
    }
}
