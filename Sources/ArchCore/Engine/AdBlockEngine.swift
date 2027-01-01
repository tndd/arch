import CryptoKit
import Foundation
import WebKit

public struct CompiledAdBlockRules: Sendable {
    /// The rules split into per-list JSON documents, each small enough
    /// for `WKContentRuleListStore` to compile. WebKit refuses the full
    /// ~150k-rule set as a single list, so compilation consumes these
    /// chunks. Within a chunk, a source list's exceptions always follow
    /// its blocks (and are repeated in every chunk of that source),
    /// because `ignore-previous-rules` only cancels rules in the same
    /// list.
    public let contentRuleListJSONChunks: [String]
    public let cosmeticSelectors: [String]
    public let domainCosmeticSelectors: [String: [String]]
    public let ruleCount: Int

    /// Every rule from every chunk as one JSON document, merged on
    /// demand. Production code only ever compiles the chunks; this
    /// combined form exists for tests and diagnostics, so it is computed
    /// lazily instead of being serialized on every rule build (the merge
    /// of ~150k rules cost seconds on the launch path).
    public var contentRuleListJSON: String {
        var bodies: [String] = []
        for chunk in contentRuleListJSONChunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { continue }
            let inner = trimmed.dropFirst().dropLast()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty {
                bodies.append(String(inner))
            }
        }
        return "[" + bodies.joined(separator: ",") + "]"
    }

    /// Placeholder used until the first background rule build lands.
    public static let empty = CompiledAdBlockRules(
        contentRuleListJSONChunks: [],
        cosmeticSelectors: [],
        domainCosmeticSelectors: [:],
        ruleCount: 0
    )
}

internal enum ParsedCustomFilter: Equatable {
    case globalCosmetic(selector: String)
    case domainCosmetic(domains: [String], selector: String)
    case networkBlock(domainOrPath: String, thirdPartyOnly: Bool)
}

public enum AdBlockEngine {
    public static let ruleListIdentifier = "dev.arch.adblocker.rules.v10"

    /// 同梱リストには Google 検索のスポンサー枠を対象にした指定がないため、ここで補う (#176)。
    internal static let googleSponsoredSelector = "#tads, #tadsb, #bottomads, [data-text-ad]"

    /// Bundled EasyPrivacy rules known to break authentication / initialization flows on
    /// web apps (e.g. Muse auth events) without blocking user-facing ads.
    public static let excludedBundledNetworkURLFilterSubstrings: [String] = [
        "muse\\.ai/api/auth/caa-events"
    ]

    /// 特定サイトの同一オリジン疎通確認などを誤遮断しないよう、同梱ネットワークルールへ付与する unless-domain 例外 (#110)。
    public static let bundledNetworkRuleUnlessDomainOverrides: [String: [String]] = [
        "/generate_204\\?": ["*gemini.google.com"]
    ]

    /// Heavy SPA / productivity web apps exempted from the 13k+ global `css-display-none`
    /// stylesheet injection so WebKit skips matching thousands of generic ad selectors on
    /// every DOM mutation (YouTube is also excluded for anti-adblock bait protection).
    public static let globalCosmeticExemptDomains: [String] = [
        "*youtube.com",
        "*youtu.be",
        "*gemini.google.com",
        "*mail.google.com",
        "*docs.google.com",
        "*drive.google.com",
        "*calendar.google.com",
        "*meet.google.com",
        "*muse.ai",
        "*github.com",
        "*claude.ai",
        "*chatgpt.com",
        "*notion.so",
        "*linear.app",
        "*figma.com",
        "*slack.com"
    ]

    // The ad / tracker / cosmetic lists are no longer hardcoded here.
    // They are converted at build time from EasyList, EasyPrivacy, and
    // Fanboy Annoyances (plus the Japanese supplement files) by
    // `scripts/convert_adblock_lists.py` and loaded from bundled
    // resources via `BundledAdBlockLists`.

    /// Derived directly from `YouTubeAdRules.allCosmeticSelectors` so Swift, `.page` CSS, and `YouTubeLayoutAudit` share one definition.
    public static var youtubeCosmeticSelectors: [String] {
        YouTubeAdRules.allCosmeticSelectors
    }

    // MARK: - Rule Parsing & Compilation

    internal static func parseCustomFilters(_ rawText: String) -> [ParsedCustomFilter] {
        var parsed: [ParsedCustomFilter] = []
        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("# ") || line == "#" || line.contains("#@#") {
                continue
            }

            if let range = line.range(of: "##") {
                let domainPrefix = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let selector = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !selector.isEmpty else { continue }
                if domainPrefix.isEmpty {
                    parsed.append(.globalCosmetic(selector: selector))
                } else {
                    let domains = domainPrefix
                        .split(separator: ",")
                        .map { AdBlockSettings.normalizeHost(String($0)) }
                        .filter { !$0.isEmpty && $0.allSatisfy(\.isASCII) }
                    if !domains.isEmpty {
                        parsed.append(.domainCosmetic(domains: domains, selector: selector))
                    }
                }
            } else if line.hasPrefix("||") {
                var target = String(line.dropFirst(2))
                for delimiter: Character in ["^", "$", "/"] {
                    if let idx = target.firstIndex(of: delimiter) {
                        target = String(target[..<idx])
                    }
                }
                let normalized = AdBlockSettings.normalizeHost(target)
                if !normalized.isEmpty, normalized.allSatisfy(\.isASCII) {
                    parsed.append(.networkBlock(domainOrPath: normalized, thirdPartyOnly: false))
                }
            } else if !line.contains(" "), !line.contains("#"), line.contains("."), line.allSatisfy(\.isASCII) {
                parsed.append(.networkBlock(domainOrPath: line.lowercased(), thirdPartyOnly: true))
            }
        }
        return parsed
    }

    internal static func hasBalancedCSSDelimiters(_ selector: String) -> Bool {
        var squareDepth = 0
        var parenDepth = 0
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for ch in selector {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if inSingleQuote {
                if ch == "'" { inSingleQuote = false }
                continue
            }
            if inDoubleQuote {
                if ch == "\"" { inDoubleQuote = false }
                continue
            }
            switch ch {
            case "'": inSingleQuote = true
            case "\"": inDoubleQuote = true
            case "[": squareDepth += 1
            case "]":
                squareDepth -= 1
                if squareDepth < 0 { return false }
            case "(": parenDepth += 1
            case ")":
                parenDepth -= 1
                if parenDepth < 0 { return false }
            case "{", "}":
                return false
            default:
                break
            }
        }
        return !inSingleQuote && !inDoubleQuote && squareDepth == 0 && parenDepth == 0
    }

    internal static func isWebKitContentBlockerCSSCompatible(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed.allSatisfy(\.isASCII)
            && !trimmed.contains(":has(")
            && hasBalancedCSSDelimiters(trimmed)
    }

    public static func buildRules(from settings: AdBlockSettings) -> CompiledAdBlockRules {
        guard settings.isEnabled else { return .empty }
        var builder = RuleBuilder(settings: settings)
        return builder.build()
    }

    // MARK: - Internal Shared Helpers

    internal static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    internal static func escapeForWebKitRegex(_ literal: String) -> String {
        let special = Set(".+*?^$()[]{}|\\")
        var result = ""
        result.reserveCapacity(literal.count * 2)
        for ch in literal {
            if special.contains(ch) {
                result.append("\\")
            }
            result.append(ch)
        }
        return result
    }

    internal static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }
}
