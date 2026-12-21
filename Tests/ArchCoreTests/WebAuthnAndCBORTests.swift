import CryptoKit
import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §14 からの移行 + Issue #2 で追加する RFC 8949 テストベクタ検証。
// 対応表:
//   "WebAuthnBridge generates valid Bitwarden PKCS#8 P-256 Passkey & cryptographically verifiable assertion" -> passkeyCreateAndAssertion()
//   "TOTPGenerator matches RFC 6238 test vector"                     -> totpRFC6238Vector()
//   "BitwardenVaultItem domain & subdomain host matching works accurately" -> vaultItemHostMatching()
//   (新規) RFC 8949 Appendix A テストベクタ                            -> cborRFC8949AppendixA()
//   (新規) COSE_Key / attestationObject のゴールデンバイト列           -> cborCOSEKeyGoldenBytes() / cborAttestationObjectGoldenBytes()
@Suite("WebAuthnAndCBOR")
struct WebAuthnAndCBORTests {

    @Test("WebAuthnBridge generates valid Bitwarden PKCS#8 P-256 Passkey & cryptographically verifiable assertion")
    func passkeyCreateAndAssertion() {
        let createReq = WebAuthnCreateRequest(
            id: "req-create-1",
            tabID: UUID(),
            origin: "https://github.com",
            rpId: "github.com",
            rpName: "GitHub",
            challengeBase64URL: Data("test-challenge-create".utf8).base64URLEncodedString(),
            userIdBase64URL: Data("user-123".utf8).base64URLEncodedString(),
            userName: "tau@example.com",
            userDisplayName: "Tau"
        )
        guard let reg = try? WebAuthnBridge.createPasskey(for: createReq) else {
            Issue.record("WebAuthnBridge.createPasskey threw")
            return
        }
        let getReq = WebAuthnGetRequest(
            id: "req-get-1",
            tabID: createReq.tabID,
            origin: "https://github.com",
            rpId: "github.com",
            challengeBase64URL: Data("test-challenge-get".utf8).base64URLEncodedString(),
            allowCredentialIDs: [reg.credentialIDBase64URL]
        )
        guard let assertion = try? WebAuthnBridge.signAssertion(for: getReq, credential: reg.bitwardenCredential),
              let payloadData = assertion.responsePayloadJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let resp = json["response"] as? [String: Any],
              let sigB64 = resp["signature"] as? String,
              let authB64 = resp["authenticatorData"] as? String,
              let clientB64 = resp["clientDataJSON"] as? String,
              let sigData = Data(base64URLEncoded: sigB64),
              let authData = Data(base64URLEncoded: authB64),
              let clientData = Data(base64URLEncoded: clientB64),
              let pkcs8 = Data(base64URLEncoded: reg.bitwardenCredential.keyValue),
              let privKey = try? CryptoKit.P256.Signing.PrivateKey(derRepresentation: pkcs8),
              let ecdsaSig = try? CryptoKit.P256.Signing.ECDSASignature(derRepresentation: sigData) else {
            Issue.record("Failed to build or parse WebAuthn assertion payload")
            return
        }
        var signedBlob = authData
        signedBlob.append(Data(CryptoKit.SHA256.hash(data: clientData)))
        #expect(privKey.publicKey.isValidSignature(ecdsaSig, for: signedBlob)
            && reg.bitwardenCredential.rpId == "github.com"
            && reg.bitwardenCredential.keyCurve == "P-256")
    }

    @Test("TOTPGenerator matches RFC 6238 test vector")
    func totpRFC6238Vector() {
        // RFC 6238 official SHA-1 test vector: secret "12345678901234567890" (Base32 GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ) at t=59 => 287082 (6 digits)
        let totpCode = TOTPGenerator.generate(
            from: "otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=6&period=30",
            now: Date(timeIntervalSince1970: 59)
        )
        #expect(totpCode?.digits == "287082")
    }

    @Test("BitwardenVaultItem domain & subdomain host matching works accurately")
    func vaultItemHostMatching() {
        let item = BitwardenVaultItem(
            id: "item-1",
            name: "GitHub",
            login: BitwardenLogin(uris: [BitwardenURI(uri: "https://github.com/login")], username: "tau")
        )
        #expect(item.matchesHost("github.com")
            && item.matchesHost("gist.github.com")
            && !item.matchesHost("gitlab.com"))
    }

    // MARK: - RFC 8949 Appendix A test vectors (encoder-supported types only:
    // unsigned/negative ints, byte strings, text strings, maps)

    private func hex(_ value: CBORValue) -> String {
        value.encode().map { String(format: "%02x", $0) }.joined()
    }

    @Test("CBOR RFC 8949 Appendix A: unsigned integers use shortest-form encoding")
    func cborUnsignedIntegers() {
        #expect(hex(.uint(0)) == "00")
        #expect(hex(.uint(1)) == "01")
        #expect(hex(.uint(10)) == "0a")
        #expect(hex(.uint(23)) == "17")
        #expect(hex(.uint(24)) == "1818")
        #expect(hex(.uint(25)) == "1819")
        #expect(hex(.uint(100)) == "1864")
        #expect(hex(.uint(1000)) == "1903e8")
        #expect(hex(.uint(1_000_000)) == "1a000f4240")
        #expect(hex(.uint(1_000_000_000_000)) == "1b000000e8d4a51000")
        #expect(hex(.uint(UInt64.max)) == "1bffffffffffffffff")
    }

    @Test("CBOR RFC 8949 Appendix A: negative integers encode as -1-n in shortest form")
    func cborNegativeIntegers() {
        #expect(hex(.int(-1)) == "20")
        #expect(hex(.int(-10)) == "29")
        #expect(hex(.int(-100)) == "3863")
        #expect(hex(.int(-1000)) == "3903e7")
        // Non-negative values passed to .int encode as major type 0
        #expect(hex(.int(0)) == "00")
        #expect(hex(.int(23)) == "17")
        #expect(hex(.int(1000)) == "1903e8")
    }

    @Test("CBOR RFC 8949 Appendix A: byte strings and text strings")
    func cborByteAndTextStrings() {
        #expect(hex(.bytes(Data())) == "40")
        #expect(hex(.bytes(Data([0x01, 0x02, 0x03, 0x04]))) == "4401020304")
        #expect(hex(.text("")) == "60")
        #expect(hex(.text("a")) == "6161")
        #expect(hex(.text("IETF")) == "6449455446")
        #expect(hex(.text("\"\\")) == "62225c")
        #expect(hex(.text("\u{00FC}")) == "62c3bc")
        #expect(hex(.text("\u{6C34}")) == "63e6b0b4")
    }

    @Test("CBOR RFC 8949 Appendix A: maps preserve pair order and encode nested values")
    func cborMaps() {
        #expect(hex(.map([])) == "a0")
        #expect(hex(.map([(.int(1), .int(2)), (.int(3), .int(4))])) == "a201020304")
        #expect(hex(.map([(.text("a"), .text("A")), (.text("b"), .text("B"))])) == "a26161614161626142")
    }

    @Test("CBOR golden bytes: COSE_Key (EC2 P-256 ES256) encoding is byte-stable")
    func cborCOSEKeyGoldenBytes() {
        // Fixed 32-byte coordinates make the production COSE_Key construction deterministic.
        let xCoord = Data((0..<32).map { UInt8($0) })
        let yCoord = Data((0..<32).map { UInt8(0xA0 + $0) })
        let coseKey = CBORValue.map([
            (.int(1), .int(2)),       // kty: EC2
            (.int(3), .int(-7)),      // alg: ES256
            (.int(-1), .int(1)),      // crv: P-256
            (.int(-2), .bytes(xCoord)),
            (.int(-3), .bytes(yCoord))
        ])
        var expected = Data([0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20])
        expected.append(xCoord)
        expected.append(0x22)
        expected.append(contentsOf: [0x58, 0x20])
        expected.append(yCoord)
        #expect(coseKey.encode() == expected)
    }

    @Test("CBOR golden bytes: attestationObject encoding is byte-stable")
    func cborAttestationObjectGoldenBytes() {
        let authData = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let attestationObject = CBORValue.map([
            (.text("fmt"), .text("none")),
            (.text("attStmt"), .map([])),
            (.text("authData"), .bytes(authData))
        ])
        var expected = Data()
        expected.append(0xA3)                                    // map(3)
        expected.append(contentsOf: [0x63, 0x66, 0x6D, 0x74])    // "fmt"
        expected.append(contentsOf: [0x64, 0x6E, 0x6F, 0x6E, 0x65]) // "none"
        expected.append(contentsOf: [0x67, 0x61, 0x74, 0x74, 0x53, 0x74, 0x6D, 0x74]) // "attStmt"
        expected.append(0xA0)                                    // {}
        expected.append(contentsOf: [0x68, 0x61, 0x75, 0x74, 0x68, 0x44, 0x61, 0x74, 0x61]) // "authData"
        expected.append(0x44)                                    // bytes(4)
        expected.append(authData)
        #expect(attestationObject.encode() == expected)
    }
}
