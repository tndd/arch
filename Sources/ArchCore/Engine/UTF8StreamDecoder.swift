import Foundation

/// TCP/QUIC チャンク境界で分断されたマルチバイト UTF-8 文字（日本語・絵文字等）を
/// 文字化けさせずに段階デコードするヘルパー。
internal struct UTF8StreamDecoder: Sendable {
    private var pending = Data()

    mutating func decode(chunk: Data) -> String {
        guard !chunk.isEmpty else { return "" }
        pending.append(chunk)
        let incompleteTail = Self.incompleteTrailingByteCount(in: pending)
        let validCount = pending.count - incompleteTail
        guard validCount > 0 else { return "" }
        let validSlice = pending.prefix(validCount)
        let text = String(decoding: validSlice, as: UTF8.self)
        if incompleteTail > 0 {
            pending = Data(pending.suffix(incompleteTail))
        } else {
            pending.removeAll(keepingCapacity: true)
        }
        return text
    }

    mutating func flush() -> String {
        guard !pending.isEmpty else { return "" }
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: false)
        return text
    }

    private static func incompleteTrailingByteCount(in data: Data) -> Int {
        let count = data.count
        guard count > 0 else { return 0 }
        let maxLookback = min(3, count)
        for offset in 1...maxLookback {
            let byte = data[data.index(data.endIndex, offsetBy: -offset)]
            if (byte & 0xC0) == 0x80 {
                continue
            }
            let expectedLength: Int
            if (byte & 0x80) == 0x00 {
                expectedLength = 1
            } else if (byte & 0xE0) == 0xC0 {
                expectedLength = 2
            } else if (byte & 0xF0) == 0xE0 {
                expectedLength = 3
            } else if (byte & 0xF8) == 0xF0 {
                expectedLength = 4
            } else {
                return 0
            }
            return offset < expectedLength ? offset : 0
        }
        return 0
    }
}
