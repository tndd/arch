import CryptoKit
import Foundation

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
