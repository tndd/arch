import CryptoKit
import Foundation
import SwiftCBOR

// MARK: - Base64URL Utilities (RFC 4648 Section 5)

public extension Data {
    init?(base64URLEncoded string: String) {
        var b64 = string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64.append(String(repeating: "=", count: 4 - remainder))
        }
        self.init(base64Encoded: b64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - RFC 8949 Canonical CBOR Encoding via SwiftCBOR (WebAuthn COSE_Key & AttestationObject)

/// WebAuthn の COSE_Key / attestationObject 生成に使う CBOR 値。
/// 符号化そのものは SwiftCBOR に委ねる（最短形の長さ表現と、
/// 符号化済みキーのバイト順によるマップキーの並べ替え＝RFC 8949 の
/// 正準順序は、SwiftCBOR の既定オプションが担保する）。
public enum CBORValue: Sendable {
    case uint(UInt64)
    case int(Int64)
    case bytes(Data)
    case text(String)
    case map([(CBORValue, CBORValue)])

    public func encode() -> Data {
        Data(CBOR.encode(swiftCBORValue))
    }

    private var swiftCBORValue: CBOR {
        switch self {
        case .uint(let v):
            return .unsignedInt(v)
        case .int(let v):
            if v >= 0 {
                return .unsignedInt(UInt64(v))
            }
            // RFC 8949 major type 1 encodes (-1 - n); SwiftCBOR's
            // negativeInt holds that n.
            return .negativeInt(UInt64(-(v + 1)))
        case .bytes(let data):
            return .byteString([UInt8](data))
        case .text(let str):
            return .utf8String(str)
        case .map(let pairs):
            var dict: [CBOR: CBOR] = [:]
            dict.reserveCapacity(pairs.count)
            for (k, v) in pairs {
                dict[k.swiftCBORValue] = v.swiftCBORValue
            }
            return .map(dict)
        }
    }
}

// MARK: - W3C WebAuthn / FIDO2 Passkey Cryptography Engine (Bitwarden-Compatible)

public struct WebAuthnCreateRequest: Identifiable, Sendable {
    public let id: String
    public let tabID: UUID
    public let origin: String
    public let rpId: String
    public let rpName: String
    public let challengeBase64URL: String
    public let userIdBase64URL: String
    public let userName: String
    public let userDisplayName: String

    public init(
        id: String,
        tabID: UUID,
        origin: String,
        rpId: String,
        rpName: String,
        challengeBase64URL: String,
        userIdBase64URL: String,
        userName: String,
        userDisplayName: String
    ) {
        self.id = id
        self.tabID = tabID
        self.origin = origin
        self.rpId = rpId
        self.rpName = rpName
        self.challengeBase64URL = challengeBase64URL
        self.userIdBase64URL = userIdBase64URL
        self.userName = userName
        self.userDisplayName = userDisplayName
    }
}

public struct WebAuthnGetRequest: Identifiable, Sendable {
    public let id: String
    public let tabID: UUID
    public let origin: String
    public let rpId: String
    public let challengeBase64URL: String
    public let allowCredentialIDs: [String]

    public init(
        id: String,
        tabID: UUID,
        origin: String,
        rpId: String,
        challengeBase64URL: String,
        allowCredentialIDs: [String]
    ) {
        self.id = id
        self.tabID = tabID
        self.origin = origin
        self.rpId = rpId
        self.challengeBase64URL = challengeBase64URL
        self.allowCredentialIDs = allowCredentialIDs
    }
}

public struct WebAuthnRegistrationResult: Sendable {
    public let credentialIDBase64URL: String
    public let responsePayloadJSON: String
    public let bitwardenCredential: BitwardenFido2Credential
}

public struct WebAuthnAssertionResult: Sendable {
    public let responsePayloadJSON: String
}

public enum WebAuthnBridgeError: LocalizedError {
    case invalidKeyValue
    case invalidChallenge
    case originMismatch
    case jsonSerializationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidKeyValue: return "Invalid Bitwarden PKCS#8 P-256 private key"
        case .invalidChallenge: return "Invalid WebAuthn challenge"
        case .originMismatch: return L10n.tr("このサイトではこのパスキーを使用できません")
        case .jsonSerializationFailed: return "Failed to encode WebAuthn response"
        }
    }
}

public enum WebAuthnBridge {
    /// Bitwarden's official registered FIDO2 AAGUID (`d548826e-79b4-db40-a3d8-11116f7e8349`)
    /// so Relying Parties recognize newly synced credentials identically to Bitwarden clients.
    private static let bitwardenAAGUIDBytes: [UInt8] = [
        0xd5, 0x48, 0x82, 0x6e, 0x79, 0xb4, 0xdb, 0x40,
        0xa3, 0xd8, 0x11, 0x11, 0x6f, 0x7e, 0x83, 0x49
    ]

    /// Creates a new W3C WebAuthn P-256 Passkey credential + matching Bitwarden `fido2Credentials` entry.
    public static func createPasskey(
        for request: WebAuthnCreateRequest,
        userVerified: Bool = true
    ) throws -> WebAuthnRegistrationResult {
        let privateKey = P256.Signing.PrivateKey()
        let pkcs8DER = privateKey.derRepresentation
        let spkiDER = privateKey.publicKey.derRepresentation

        // 16-byte random credential ID (matching Bitwarden UUID-based FIDO2 credential IDs)
        let uuid = UUID()
        let rawCredentialID: Data = withUnsafeBytes(of: uuid.uuid) { Data($0) }
        let credentialIDB64 = rawCredentialID.base64URLEncodedString()

        // 1) clientDataJSON
        let clientDataJSON = try buildClientDataJSON(
            type: "webauthn.create",
            challenge: request.challengeBase64URL,
            origin: request.origin
        )

        // 2) COSE_Key (EC2 P-256 ES256: {1: 2, 3: -7, -1: 1, -2: x, -3: y})
        let rawPub = privateKey.publicKey.rawRepresentation // 64 bytes: 32B X + 32B Y
        let xCoord = rawPub.prefix(32)
        let yCoord = rawPub.suffix(32)
        let coseKeyCBOR = CBORValue.map([
            (.int(1), .int(2)),       // kty: EC2
            (.int(3), .int(-7)),      // alg: ES256
            (.int(-1), .int(1)),      // crv: P-256
            (.int(-2), .bytes(xCoord)),
            (.int(-3), .bytes(yCoord))
        ]).encode()

        // 3) authenticatorData: rpIdHash(32) || flags(1) || signCount(4) || attestedCredentialData
        // Flags: UP(0x01) | UV(0x04) | BE(0x08) | BS(0x10) | AT(0x40) = 0x5D (synced passkey + attested cred)
        var authData = Data()
        authData.append(Data(SHA256.hash(data: Data(request.rpId.utf8))))
        // 本人確認をしていないときは UV を立てない。サイト側に確認済みと誤って伝えないため。
        authData.append(userVerified ? 0x5D : 0x59)
        authData.append(contentsOf: [0, 0, 0, 0]) // signCount = 0 (standard for multi-device passkeys)
        authData.append(contentsOf: bitwardenAAGUIDBytes)
        var credLenBE = UInt16(rawCredentialID.count).bigEndian
        authData.append(Data(bytes: &credLenBE, count: 2))
        authData.append(rawCredentialID)
        authData.append(coseKeyCBOR)

        // 4) attestationObject = CBOR { "fmt": "none", "attStmt": {}, "authData": authData }
        let attestationObject = CBORValue.map([
            (.text("fmt"), .text("none")),
            (.text("attStmt"), .map([])),
            (.text("authData"), .bytes(authData))
        ]).encode()

        let payload: [String: Any] = [
            "id": credentialIDB64,
            "rawId": credentialIDB64,
            "type": "public-key",
            "authenticatorAttachment": "platform",
            "response": [
                "clientDataJSON": clientDataJSON.base64URLEncodedString(),
                "attestationObject": attestationObject.base64URLEncodedString(),
                "authenticatorData": authData.base64URLEncodedString(),
                "publicKey": spkiDER.base64URLEncodedString(),
                "publicKeyAlgorithm": -7,
                "transports": ["internal", "hybrid"]
            ]
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let payloadJSON = String(data: payloadData, encoding: .utf8) else {
            throw WebAuthnBridgeError.jsonSerializationFailed
        }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let bwCred = BitwardenFido2Credential(
            credentialId: uuid.uuidString.lowercased(),
            keyType: "public-key",
            keyAlgorithm: "ECDSA",
            keyCurve: "P-256",
            keyValue: pkcs8DER.base64URLEncodedString(),
            rpId: request.rpId,
            rpName: request.rpName.isEmpty ? request.rpId : request.rpName,
            counter: "0",
            userHandle: request.userIdBase64URL,
            userName: request.userName,
            userDisplayName: request.userDisplayName.isEmpty ? request.userName : request.userDisplayName,
            discoverable: "true",
            creationDate: isoFormatter.string(from: Date())
        )

        return WebAuthnRegistrationResult(
            credentialIDBase64URL: credentialIDB64,
            responsePayloadJSON: payloadJSON,
            bitwardenCredential: bwCred
        )
    }

    /// Signs a W3C WebAuthn assertion using a Bitwarden-stored PKCS#8 P-256 Passkey credential.
    public static func signAssertion(
        for request: WebAuthnGetRequest,
        credential: BitwardenFido2Credential,
        userVerified: Bool = true
    ) throws -> WebAuthnAssertionResult {
        // 鍵は登録時と同じ rpId にだけ使う。
        guard credential.rpId.lowercased() == request.rpId.lowercased(),
              WebAuthnOriginPolicy.isAllowed(rpId: request.rpId, forOrigin: request.origin) else {
            throw WebAuthnBridgeError.originMismatch
        }
        guard let pkcs8Data = Data(base64URLEncoded: credential.keyValue),
              let privateKey = try? P256.Signing.PrivateKey(derRepresentation: pkcs8Data) else {
            throw WebAuthnBridgeError.invalidKeyValue
        }

        let rawCredentialID = credential.rawCredentialIDData
        let credentialIDB64 = rawCredentialID.base64URLEncodedString()

        // 1) clientDataJSON
        let clientDataJSON = try buildClientDataJSON(
            type: "webauthn.get",
            challenge: request.challengeBase64URL,
            origin: request.origin
        )
        let clientDataHash = Data(SHA256.hash(data: clientDataJSON))

        // 2) authenticatorData: rpIdHash(32) || flags(1: UP|UV|BE|BS = 0x1D) || signCount(4)
        let counterVal = UInt32(credential.counter ?? "0") ?? 0
        var counterBE = counterVal.bigEndian

        var authData = Data()
        authData.append(Data(SHA256.hash(data: Data(request.rpId.utf8))))
        authData.append(userVerified ? 0x1D : 0x19)
        authData.append(Data(bytes: &counterBE, count: 4))

        // 3) ECDSA-SHA256 signature over (authData || SHA256(clientDataJSON)) in ASN.1 DER format
        var signedBlob = Data(capacity: authData.count + clientDataHash.count)
        signedBlob.append(authData)
        signedBlob.append(clientDataHash)
        let signature = try privateKey.signature(for: signedBlob)
        let sigDER = signature.derRepresentation

        let userHandleB64: String
        if let rawUH = credential.userHandle, !rawUH.isEmpty {
            // Bitwarden stores userHandle as Base64 or Base64URL
            if let decoded = Data(base64Encoded: rawUH) ?? Data(base64URLEncoded: rawUH) {
                userHandleB64 = decoded.base64URLEncodedString()
            } else {
                userHandleB64 = Data(rawUH.utf8).base64URLEncodedString()
            }
        } else {
            userHandleB64 = ""
        }

        let payload: [String: Any] = [
            "id": credentialIDB64,
            "rawId": credentialIDB64,
            "type": "public-key",
            "authenticatorAttachment": "platform",
            "response": [
                "clientDataJSON": clientDataJSON.base64URLEncodedString(),
                "authenticatorData": authData.base64URLEncodedString(),
                "signature": sigDER.base64URLEncodedString(),
                "userHandle": userHandleB64
            ]
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let payloadJSON = String(data: payloadData, encoding: .utf8) else {
            throw WebAuthnBridgeError.jsonSerializationFailed
        }

        return WebAuthnAssertionResult(responsePayloadJSON: payloadJSON)
    }

    private static func buildClientDataJSON(type: String, challenge: String, origin: String) throws -> Data {
        let obj: [String: Any] = [
            "type": type,
            "challenge": challenge,
            "origin": origin,
            "crossOrigin": false
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else {
            throw WebAuthnBridgeError.jsonSerializationFailed
        }
        return data
    }
}
