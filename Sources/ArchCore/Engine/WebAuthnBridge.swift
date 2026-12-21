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

// MARK: - RFC 6238 TOTP Generator (Pure Swift CryptoKit, 0ms Latency)

public enum TOTPGenerator {
    public struct Code: Equatable, Sendable {
        public let digits: String
        public let secondsRemaining: Int
        public let period: Int
    }

    public static func generate(from rawSecretOrURI: String, now: Date = Date()) -> Code? {
        let trimmed = rawSecretOrURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var secretString = trimmed
        var digits = 6
        var period = 30
        var algorithm = "SHA1"

        if trimmed.lowercased().hasPrefix("otpauth://"),
           let comps = URLComponents(string: trimmed) {
            let queryItems = comps.queryItems ?? []
            if let s = queryItems.first(where: { $0.name.lowercased() == "secret" })?.value {
                secretString = s
            }
            if let d = queryItems.first(where: { $0.name.lowercased() == "digits" })?.value, let n = Int(d), (6...8).contains(n) {
                digits = n
            }
            if let p = queryItems.first(where: { $0.name.lowercased() == "period" })?.value, let n = Int(p), n > 0 {
                period = n
            }
            if let a = queryItems.first(where: { $0.name.lowercased() == "algorithm" })?.value {
                algorithm = a.uppercased()
            }
        }

        guard let keyData = decodeBase32(secretString), !keyData.isEmpty else {
            return nil
        }

        let epoch = Int(now.timeIntervalSince1970)
        let counter = UInt64(max(0, epoch / period))
        let remaining = period - (epoch % period)

        var bigEndianCounter = counter.bigEndian
        let counterData = Data(bytes: &bigEndianCounter, count: 8)
        let symKey = SymmetricKey(data: keyData)

        let hmacBytes: [UInt8]
        switch algorithm {
        case "SHA256":
            hmacBytes = Array(HMAC<SHA256>.authenticationCode(for: counterData, using: symKey))
        case "SHA512":
            hmacBytes = Array(HMAC<SHA512>.authenticationCode(for: counterData, using: symKey))
        default:
            hmacBytes = Array(HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: symKey))
        }

        guard let last = hmacBytes.last else { return nil }
        let offset = Int(last & 0x0f)
        guard offset + 4 <= hmacBytes.count else { return nil }

        let truncated: UInt32 =
            ((UInt32(hmacBytes[offset]) & 0x7f) << 24)
            | (UInt32(hmacBytes[offset + 1]) << 16)
            | (UInt32(hmacBytes[offset + 2]) << 8)
            | UInt32(hmacBytes[offset + 3])

        let mod = UInt32(pow(10.0, Double(digits)))
        let codeInt = truncated % mod
        let formatted = String(format: "%0*u", digits, codeInt)
        return Code(digits: formatted, secondsRemaining: remaining, period: period)
    }

    public static func decodeBase32(_ input: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (i, ch) in alphabet.enumerated() {
            lookup[ch] = UInt8(i)
        }

        let clean = input.uppercased().filter { $0 != " " && $0 != "-" && $0 != "=" }
        guard !clean.isEmpty else { return nil }

        var output = Data()
        var buffer: UInt32 = 0
        var bitsLeft = 0

        for ch in clean {
            guard let val = lookup[ch] else { return nil }
            buffer = (buffer << 5) | UInt32(val)
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                output.append(UInt8((buffer >> bitsLeft) & 0xff))
            }
        }
        return output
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
    case jsonSerializationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidKeyValue: return "Invalid Bitwarden PKCS#8 P-256 private key"
        case .invalidChallenge: return "Invalid WebAuthn challenge"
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
    public static func createPasskey(for request: WebAuthnCreateRequest) throws -> WebAuthnRegistrationResult {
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
        authData.append(0x5D)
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
        credential: BitwardenFido2Credential
    ) throws -> WebAuthnAssertionResult {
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
        authData.append(0x1D)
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

    // MARK: - Injected WebAuthn + Password Autofill / Save Bridge JS (Isolated Content World)

    /// Legacy combined entry point (retained for compatibility with existing checks).
    public static func userScriptSource(passkeyEnabled: Bool, promptSavePasswords: Bool) -> String {
        let token = "compat"
        let pageJS = passkeyEnabled ? pageWorldPasskeyShimSource(channelToken: token) : ""
        let clientJS = clientWorldVaultScriptSource(
            passkeyEnabled: passkeyEnabled,
            promptSavePasswords: promptSavePasswords,
            channelToken: token
        )
        return pageJS + "\n" + clientJS
    }

    /// Minimal `.page`-world WebAuthn shim:
    /// - Leaves ZERO `window.__arch*` globals on `window`
    /// - NEVER accesses `window.webkit`
    /// - Masks `navigator.credentials.create/get` `toString()` as `[native code]`
    /// - Communicates with `WKContentWorld.defaultClient` via a private per-tab `CustomEvent` pair
    public static func pageWorldPasskeyShimSource(channelToken: String) -> String {
        let reqEvent = "__wa_req_\(channelToken)"
        let resEvent = "__wa_res_\(channelToken)"

        return """
        (function() {
            if (!window.isSecureContext || !navigator.credentials) return;

            const reqEventName = "\(reqEvent)";
            const resEventName = "\(resEvent)";
            const pending = new Map();
            let reqSeq = 1;

            function toB64Url(buf) {
                if (!buf) return '';
                const bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf.buffer ? buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength) : buf);
                let bin = '';
                for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
                return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
            }

            function fromB64Url(str) {
                if (!str) return new ArrayBuffer(0);
                let b64 = String(str).replace(/-/g, '+').replace(/_/g, '/');
                while (b64.length % 4) b64 += '=';
                const bin = atob(b64);
                const out = new Uint8Array(bin.length);
                for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
                return out.buffer;
            }

            const origGet = navigator.credentials.get.bind(navigator.credentials);
            const origCreate = navigator.credentials.create.bind(navigator.credentials);

            document.addEventListener(resEventName, function(e) {
                let parsed;
                try {
                    parsed = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                } catch (_) { return; }
                if (!parsed || !parsed.reqId) return;

                const entry = pending.get(parsed.reqId);
                if (!entry) return;
                pending.delete(parsed.reqId);

                const result = parsed.result || {};
                if (result.fallback) {
                    const fn = entry.kind === 'create' ? origCreate : origGet;
                    fn(entry.rawOptions).then(entry.resolve, entry.reject);
                    return;
                }
                if (result.error) {
                    entry.reject(new DOMException(result.error, result.errorName || 'NotAllowedError'));
                    return;
                }
                try {
                    const p = result.payload;
                    const rawId = fromB64Url(p.rawId);
                    const resp = p.response || {};
                    const clientDataJSON = fromB64Url(resp.clientDataJSON);

                    if (entry.kind === 'create') {
                        const attestationObject = fromB64Url(resp.attestationObject);
                        const authenticatorData = fromB64Url(resp.authenticatorData);
                        const publicKey = fromB64Url(resp.publicKey);
                        const transports = resp.transports || ['internal', 'hybrid'];
                        const cred = {
                            id: p.id,
                            rawId,
                            type: 'public-key',
                            authenticatorAttachment: p.authenticatorAttachment || 'platform',
                            response: {
                                clientDataJSON,
                                attestationObject,
                                getTransports: () => transports,
                                getAuthenticatorData: () => authenticatorData,
                                getPublicKey: () => publicKey,
                                getPublicKeyAlgorithm: () => resp.publicKeyAlgorithm ?? -7
                            },
                            getClientExtensionResults: () => ({}),
                            toJSON: () => p
                        };
                        entry.resolve(cred);
                    } else {
                        const authenticatorData = fromB64Url(resp.authenticatorData);
                        const signature = fromB64Url(resp.signature);
                        const userHandle = resp.userHandle ? fromB64Url(resp.userHandle) : null;
                        const cred = {
                            id: p.id,
                            rawId,
                            type: 'public-key',
                            authenticatorAttachment: p.authenticatorAttachment || 'platform',
                            response: {
                                clientDataJSON,
                                authenticatorData,
                                signature,
                                userHandle
                            },
                            getClientExtensionResults: () => ({}),
                            toJSON: () => p
                        };
                        entry.resolve(cred);
                    }
                } catch (err) {
                    entry.reject(new DOMException(String(err), 'OperationError'));
                }
            });

            const wrappedCreate = function create(options) {
                if (!options || !options.publicKey) {
                    return origCreate(options);
                }
                const pk = options.publicKey;
                const reqId = 'wa-' + (reqSeq++) + '-' + Date.now();
                return new Promise((resolve, reject) => {
                    pending.set(reqId, { kind: 'create', rawOptions: options, resolve, reject });
                    try {
                        document.dispatchEvent(new CustomEvent(reqEventName, {
                            detail: JSON.stringify({
                                action: 'create',
                                requestId: reqId,
                                origin: window.location.origin,
                                rpId: (pk.rp && pk.rp.id) || window.location.hostname,
                                rpName: (pk.rp && pk.rp.name) || document.title || window.location.hostname,
                                challenge: toB64Url(pk.challenge),
                                userId: pk.user ? toB64Url(pk.user.id) : '',
                                userName: (pk.user && pk.user.name) || '',
                                userDisplayName: (pk.user && pk.user.displayName) || ''
                            })
                        }));
                    } catch (err) {
                        pending.delete(reqId);
                        origCreate(options).then(resolve, reject);
                    }
                });
            };

            const wrappedGet = function get(options) {
                if (!options || !options.publicKey) {
                    return origGet(options);
                }
                if (options.mediation === 'conditional') {
                    return origGet(options);
                }
                const pk = options.publicKey;
                const reqId = 'wa-' + (reqSeq++) + '-' + Date.now();
                const allowIds = Array.isArray(pk.allowCredentials)
                    ? pk.allowCredentials.map(c => toB64Url(c.id)).filter(Boolean)
                    : [];
                return new Promise((resolve, reject) => {
                    pending.set(reqId, { kind: 'get', rawOptions: options, resolve, reject });
                    try {
                        document.dispatchEvent(new CustomEvent(reqEventName, {
                            detail: JSON.stringify({
                                action: 'get',
                                requestId: reqId,
                                origin: window.location.origin,
                                rpId: pk.rpId || window.location.hostname,
                                challenge: toB64Url(pk.challenge),
                                allowCredentials: allowIds
                            })
                        }));
                    } catch (err) {
                        pending.delete(reqId);
                        origGet(options).then(resolve, reject);
                    }
                });
            };

            try {
                Object.defineProperty(wrappedCreate, 'toString', { value: () => 'function create() { [native code] }' });
                Object.defineProperty(wrappedGet, 'toString', { value: () => 'function get() { [native code] }' });
            } catch (_) {}

            navigator.credentials.create = wrappedCreate;
            navigator.credentials.get = wrappedGet;

            if (window.PublicKeyCredential) {
                try {
                    const uvpa = () => Promise.resolve(true);
                    const cma = () => Promise.resolve(false);
                    Object.defineProperty(uvpa, 'toString', { value: () => 'function isUserVerifyingPlatformAuthenticatorAvailable() { [native code] }' });
                    Object.defineProperty(cma, 'toString', { value: () => 'function isConditionalMediationAvailable() { [native code] }' });
                    window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = uvpa;
                    window.PublicKeyCredential.isConditionalMediationAvailable = cma;
                } catch (_) {}
            }
        })();
        """
    }

    /// Runs 100% inside `WKContentWorld.defaultClient` (completely invisible to page JS):
    /// - Relays WebAuthn requests/responses between `.page` CustomEvents and `archWebAuthn`
    /// - Provides `__archFillCredentials` for Bitwarden autofill
    /// - Observes form `submit` events to offer saving new passwords via `archAutofill`
    public static func clientWorldVaultScriptSource(
        passkeyEnabled: Bool,
        promptSavePasswords: Bool,
        channelToken: String
    ) -> String {
        let passkeyFlag = passkeyEnabled ? "true" : "false"
        let saveFlag = promptSavePasswords ? "true" : "false"
        let reqEvent = "__wa_req_\(channelToken)"
        let resEvent = "__wa_res_\(channelToken)"

        return """
        (function() {
            if (window.__archVaultClientInstalled) return;
            window.__archVaultClientInstalled = true;

            const reqEventName = "\(reqEvent)";
            const resEventName = "\(resEvent)";

            if (\(passkeyFlag)) {
                document.addEventListener(reqEventName, (e) => {
                    try {
                        const msg = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                        if (msg && msg.requestId) {
                            window.webkit?.messageHandlers?.archWebAuthn?.postMessage(msg);
                        }
                    } catch (_) {}
                });

                window.__archWebAuthnResolve = function(reqId, result) {
                    try {
                        document.dispatchEvent(new CustomEvent(resEventName, {
                            detail: JSON.stringify({ reqId, result })
                        }));
                    } catch (_) {}
                };
            }

            // Password Autofill (operates directly on shared DOM from isolated client world)
            function setNativeInputValue(el, value) {
                if (!el) return;
                const proto = el instanceof HTMLInputElement ? HTMLInputElement.prototype : Object.getPrototypeOf(el);
                const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                if (setter) setter.call(el, value);
                else el.value = value;
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }

            window.__archFillCredentials = function(username, password) {
                const isVisible = (el) => {
                    if (!el || el.disabled || el.readOnly) return false;
                    const r = el.getBoundingClientRect();
                    return r.width > 0 && r.height > 0;
                };
                const inputs = Array.from(document.querySelectorAll('input')).filter(isVisible);
                const passField = inputs.find(i => i.type === 'password');
                let userField = null;
                if (passField && passField.form) {
                    const formInputs = Array.from(passField.form.querySelectorAll('input')).filter(isVisible);
                    userField = formInputs.find(i => ['email', 'text', 'tel'].includes(i.type) && i !== passField);
                }
                if (!userField) {
                    userField = inputs.find(i =>
                        i.type === 'email'
                        || (i.type === 'text' && /user|mail|login|id|account/i.test((i.name || '') + ' ' + (i.id || '') + ' ' + (i.autocomplete || '')))
                    ) || inputs.find(i => i.type === 'text');
                }
                let filled = false;
                if (userField && username) {
                    setNativeInputValue(userField, username);
                    filled = true;
                }
                if (passField && password) {
                    setNativeInputValue(passField, password);
                    filled = true;
                }
                return filled;
            };

            if (\(saveFlag)) {
                function captureFormCredentials(root) {
                    try {
                        const scope = root || document;
                        const passInput = scope.querySelector('input[type="password"]');
                        if (!passInput || !passInput.value || passInput.value.length < 3) return;
                        const form = passInput.form || scope;
                        const candidates = Array.from(form.querySelectorAll('input[type="email"], input[type="text"], input[type="tel"], input:not([type])'));
                        const userInput = candidates.find(i => i !== passInput && i.value && i.value.trim().length > 0);
                        const username = userInput ? userInput.value.trim() : '';
                        window.webkit?.messageHandlers?.archAutofill?.postMessage({
                            action: 'credentialsSubmitted',
                            url: window.location.href,
                            host: window.location.hostname,
                            title: document.title || window.location.hostname,
                            username,
                            password: passInput.value
                        });
                    } catch (_) {}
                }

                document.addEventListener('submit', (e) => {
                    captureFormCredentials(e.target);
                }, true);
            }

            // Detect visible login / password / passkey input fields so Arch can show the contextual
            // Key icon in the URL bar ONLY on pages where credentials can actually be entered.
            let lastLoginPresence = null;
            function checkLoginFormPresence() {
                try {
                    const selectors = [
                        'input[type="password"]',
                        'input[autocomplete~="current-password"]',
                        'input[autocomplete~="new-password"]',
                        'input[autocomplete~="username"]',
                        'input[autocomplete~="webauthn"]',
                        'input[autocomplete="one-time-code"]'
                    ].join(', ');
                    const candidates = document.querySelectorAll(selectors);
                    let found = false;
                    for (const el of candidates) {
                        if (el.disabled || el.readOnly) continue;
                        const style = window.getComputedStyle(el);
                        if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) continue;
                        const rect = el.getBoundingClientRect();
                        if (rect.width >= 24 && rect.height >= 12) {
                            found = true;
                            break;
                        }
                    }
                    if (found !== lastLoginPresence) {
                        lastLoginPresence = found;
                        window.webkit?.messageHandlers?.archAutofill?.postMessage({
                            action: 'loginFormPresence',
                            hasLoginForm: found
                        });
                    }
                } catch (_) {}
            }

            let loginDetectTimer = null;
            function scheduleLoginDetect() {
                if (loginDetectTimer) return;
                loginDetectTimer = setTimeout(() => {
                    loginDetectTimer = null;
                    checkLoginFormPresence();
                }, 220);
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', checkLoginFormPresence, { once: true });
            } else {
                checkLoginFormPresence();
            }
            setTimeout(checkLoginFormPresence, 750);

            const loginObserver = new MutationObserver(scheduleLoginDetect);
            if (document.documentElement) {
                loginObserver.observe(document.documentElement, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ['type', 'style', 'class', 'hidden', 'autocomplete']
                });
            }
        })();
        """
    }
}
