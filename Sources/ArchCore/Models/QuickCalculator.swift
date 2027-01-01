import Foundation

/// 純 Swift の安全な数式評価エンジン（ObjC `NSExpression` のクラッシュを回避、#158）。
/// 対応演算子: `+`, `-`, `*` (`×`), `/` (`÷`), `%`, `^`, 括弧 `()`, 単項 `+/-`, 小数, カンマ区切り, 全角数字・記号。
public enum QuickCalculator {
    public static func evaluate(_ rawInput: String) -> Double? {
        let normalized = normalize(rawInput)
        guard !normalized.isEmpty else { return nil }
        // 数字も括弧も演算子も含まない単なる文字列は弾く
        guard normalized.contains(where: { $0.isNumber }) else { return nil }

        var parser = Parser(input: Array(normalized))
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              value.isFinite else {
            return nil
        }
        return value
    }

    private static func cleanDouble(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        // 0.1 + 0.2 のような二進浮動小数点誤差のみを安全に除去し、大数でのオーバーフロー・仮数部劣化を防ぐ
        if abs(value) < 1e12 {
            let rounded = (value * 1_000_000_000_000).rounded() / 1_000_000_000_000
            return rounded == 0 ? 0 : rounded
        }
        return value == 0 ? 0 : value
    }

    public static func format(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let cleaned = cleanDouble(value)
        if abs(cleaned) >= 1e15 || (abs(cleaned) > 0 && abs(cleaned) < 1e-9) {
            return String(cleaned)
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 10
        formatter.usesGroupingSeparator = abs(cleaned) >= 1000
        return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
    }

    public static func rawCopyString(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let cleaned = cleanDouble(value)
        if abs(cleaned) >= 1e15 || (abs(cleaned) > 0 && abs(cleaned) < 1e-9) {
            return String(cleaned)
        }
        if cleaned.truncatingRemainder(dividingBy: 1) == 0 && abs(cleaned) < 9_007_199_254_740_992 {
            return String(Int64(cleaned))
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 10
        return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
    }

    private static func normalize(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            // 全角英数・記号 (FF01..FF5E) を半角へ変換
            if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E,
               let half = UnicodeScalar(scalar.value - 0xFEE0) {
                result.unicodeScalars.append(half)
                continue
            }
            switch scalar {
            case "×", "✕": result.append("*")
            case "÷": result.append("/")
            case "−", "ー": result.append("-")
            case " ", "\t", "\n", "\r", "\u{3000}", ",":
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private struct Parser {
        let chars: [Character]
        var idx: Int = 0

        init(input: [Character]) {
            self.chars = input
        }

        var isAtEnd: Bool { idx >= chars.count }
        var current: Character? { isAtEnd ? nil : chars[idx] }

        mutating func parseExpression() -> Double? {
            guard var left = parseTerm() else { return nil }
            while let ch = current, ch == "+" || ch == "-" {
                idx += 1
                guard let right = parseTerm() else { return nil }
                left = (ch == "+") ? (left + right) : (left - right)
            }
            return left
        }

        mutating func parseTerm() -> Double? {
            guard var left = parseUnary() else { return nil }
            while let ch = current, ch == "*" || ch == "/" || ch == "%" {
                idx += 1
                guard let right = parseUnary() else { return nil }
                if ch == "*" {
                    left *= right
                } else if ch == "/" {
                    guard right != 0 else { return nil }
                    left /= right
                } else {
                    guard right != 0 else { return nil }
                    left = left.truncatingRemainder(dividingBy: right)
                }
            }
            return left
        }

        mutating func parseUnary() -> Double? {
            if let ch = current, ch == "+" || ch == "-" {
                idx += 1
                guard let operand = parseUnary() else { return nil }
                return ch == "-" ? -operand : operand
            }
            return parsePower()
        }

        mutating func parsePower() -> Double? {
            guard let base = parsePrimary() else { return nil }
            if current == "^" {
                idx += 1
                // 右辺は単項符号を許す（例: 2^-3 = 0.125）一方、-2^2 は -(2^2) = -4 になる標準数学の優先順位
                guard let exp = parseUnary() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func parsePrimary() -> Double? {
            guard let ch = current else { return nil }
            if ch == "(" {
                idx += 1
                guard let val = parseExpression(), current == ")" else { return nil }
                idx += 1
                return val
            }
            let start = idx
            var seenDot = false
            while let c = current {
                if c.isNumber {
                    idx += 1
                } else if c == "." && !seenDot {
                    seenDot = true
                    idx += 1
                } else {
                    break
                }
            }
            guard idx > start else { return nil }
            return Double(String(chars[start..<idx]))
        }
    }
}
