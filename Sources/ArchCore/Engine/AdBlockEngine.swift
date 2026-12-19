import Foundation
import WebKit

public struct CompiledAdBlockRules: Sendable {
    public let contentRuleListJSON: String
    public let cosmeticSelectors: [String]
    public let domainCosmeticSelectors: [String: [String]]
    public let ruleCount: Int
}

internal enum ParsedCustomFilter: Equatable {
    case globalCosmetic(selector: String)
    case domainCosmetic(domains: [String], selector: String)
    case networkBlock(domainOrPath: String, thirdPartyOnly: Bool)
}

public enum AdBlockEngine {
    public static let ruleListIdentifier = "dev.arch.adblocker.rules.v6"

    public static let defaultAdDomains: [String] = [
        // Global major ad networks
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "adservice.google.co.jp",
        "pagead2.googlesyndication.com",
        "tpc.googlesyndication.com",
        "fundingchoicesmessages.google.com",
        "amazon-adsystem.com",
        "aax.amazon-adsystem.com",
        "adnxs.com",
        "adsrvr.org",
        "advertising.com",
        "adform.net",
        "adroll.com",
        "criteo.com",
        "criteo.net",
        "outbrain.com",
        "taboola.com",
        "pubmatic.com",
        "rubiconproject.com",
        "openx.net",
        "casalemedia.com",
        "indexww.com",
        "smartadserver.com",
        "moatads.com",
        "mediavine.com",
        "revcontent.com",
        "mgid.com",
        "bidswitch.net",
        "sharethrough.com",
        "triplelift.com",
        "teads.tv",
        "yieldmo.com",
        "33across.com",
        "popads.net",
        "propellerads.com",
        "exoclick.com",
        "juicyads.com",
        "trafficjunky.net",
        "adsterra.com",
        "spotxchange.com",
        "springserve.com",
        "imasdk.googleapis.com",
        "static.doubleclick.net",
        "s0.2mdn.net",
        // Major JP ad networks
        "microad.jp",
        "microad.net",
        "geniee.jp",
        "gsspcln.jp",
        "i-mobile.co.jp",
        "imobile.co.jp",
        "nend.net",
        "fluct.jp",
        "adingo.jp",
        "logly.co.jp",
        "popin.cc",
        "ad-stir.com",
        "astrsk.net",
        "im-apps.net",
        "yads.c.yimg.jp",
        "yads.yahoo.co.jp",
        "fam-ad.com",
        "a8.net",
        "valuecommerce.com",
        "accesstrade.net",
        "xmax.jp",
        "adtdp.com",
        "ladsp.com",
        "socdm.com",
        "fout.jp",
        "uzou.jp",
        "speee-ad.akamaized.net",
        "d-cache.microad.jp",
        "ads.yahoo.com",
        "ads.nicovideo.jp"
    ]

    /// First-party & specialized ad endpoints that do not trip YouTube's anti-adblock delay.
    /// Note: WebKit regex engine does not support disjunctions (`|`).
    public static let specializedURLFilters: [String] = []

    public static let defaultTrackerDomains: [String] = [
        "google-analytics.com",
        "analytics.google.com",
        "googletagmanager.com",
        "connect.facebook.net",
        "pixel.facebook.com",
        "analytics.tiktok.com",
        "static.ads-twitter.com",
        "analytics.twitter.com",
        "bat.bing.com",
        "clarity.ms",
        "hotjar.com",
        "static.hotjar.com",
        "mixpanel.com",
        "segment.io",
        "segment.com",
        "amplitude.com",
        "scorecardresearch.com",
        "quantserve.com",
        "newrelic.com",
        "bam.nr-data.net",
        "fullstory.com",
        "mouseflow.com",
        "crazyegg.com",
        "omtrdc.net",
        "demdex.net",
        "krxd.net",
        "bluekai.com",
        "rlcdn.com",
        "b.hatena.ne.jp/js/bookmark_button",
        "tr.line.me",
        "yjtag.yahoo.co.jp",
        "b92.yahoo.co.jp"
    ]

    public static let defaultCosmeticSelectors: [String] = [
        "ins.adsbygoogle",
        "[id^='google_ads_iframe']",
        "[id^='div-gpt-ad']",
        "[data-ad-slot]",
        "[data-google-query-id]",
        ".adsbygoogle",
        ".ad-container",
        ".ad-banner",
        ".ad-wrapper",
        ".sponsored-post",
        ".taboola-container",
        "#taboola-below-article-thumbnails",
        ".OUTBRAIN",
        "[class*='outbrain']",
        "[id*='outbrain']",
        ".criteo-ad",
        "iframe[src*='doubleclick.net']",
        "iframe[src*='googlesyndication.com']",
        "iframe[src*='yads.']"
    ]

    /// Derived directly from `YouTubeAdRules.allCosmeticSelectors` so Swift, `.page` CSS, and `YouTubeLayoutAudit` share one definition.
    public static var youtubeCosmeticSelectors: [String] {
        YouTubeAdRules.allCosmeticSelectors
    }

    public static let defaultAnnoyanceSelectors: [String] = [
        "#onetrust-consent-sdk",
        ".cc-window",
        ".cookie-banner",
        "#cookie-notice",
        "[aria-label='cookieconsent']"
    ]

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
        guard settings.isEnabled else {
            return CompiledAdBlockRules(
                contentRuleListJSON: "[]",
                cosmeticSelectors: [],
                domainCosmeticSelectors: [:],
                ruleCount: 0
            )
        }

        let unlessDomains = settings.normalizedDisabledDomains.map { "*\($0)" }

        var rules: [[String: Any]] = []
        var cosmeticSelectors: [String] = []
        var domainCosmeticSelectors: [String: [String]] = [:]

        func makeURLFilter(for domainOrPath: String) -> String {
            let escaped = escapeForWebKitRegex(domainOrPath)
            if domainOrPath.contains("/") {
                return "^https?://([^/]+\\.)?\(escaped)"
            }
            return "^https?://([^/]+\\.)?\(escaped)[:/]"
        }

        func appendNetworkBlock(_ domainOrPath: String, thirdPartyOnly: Bool) {
            let clean = domainOrPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, clean.allSatisfy(\.isASCII) else { return }
            var trigger: [String: Any] = [
                "url-filter": makeURLFilter(for: clean)
            ]
            if thirdPartyOnly {
                trigger["load-type"] = ["third-party"]
            }
            var excluded = unlessDomains
            if thirdPartyOnly, YouTubeAdRules.canaryDomains.contains(clean) {
                for ytHost in ["*youtube.com", "*youtu.be"] where !excluded.contains(ytHost) {
                    excluded.append(ytHost)
                }
            }
            if !excluded.isEmpty {
                trigger["unless-domain"] = excluded
            }
            rules.append([
                "trigger": trigger,
                "action": ["type": "block"]
            ])
        }

        func appendRawURLFilterBlock(_ urlFilter: String) {
            var trigger: [String: Any] = [
                "url-filter": urlFilter
            ]
            if !unlessDomains.isEmpty {
                trigger["unless-domain"] = unlessDomains
            }
            rules.append([
                "trigger": trigger,
                "action": ["type": "block"]
            ])
        }

        func appendCSSHide(_ selector: String, ifDomains: [String]? = nil, extraUnlessDomains: [String] = []) {
            let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII) else { return }
            var trigger: [String: Any] = [
                "url-filter": ".*"
            ]
            if let ifDomains {
                guard !ifDomains.isEmpty else { return }
                trigger["if-domain"] = ifDomains
            } else {
                var excluded = unlessDomains
                for d in extraUnlessDomains where !excluded.contains(d) {
                    excluded.append(d)
                }
                if !excluded.isEmpty {
                    trigger["unless-domain"] = excluded
                }
            }
            rules.append([
                "trigger": trigger,
                "action": [
                    "type": "css-display-none",
                    "selector": trimmed
                ]
            ])
        }

        if settings.blockAds {
            for domain in defaultAdDomains {
                appendNetworkBlock(domain, thirdPartyOnly: true)
            }
            for filter in specializedURLFilters {
                appendRawURLFilterBlock(filter)
            }
            cosmeticSelectors.append(contentsOf: defaultCosmeticSelectors)

            if !settings.isDomainDisabled("youtube.com") {
                let ytSelectors = youtubeCosmeticSelectors
                domainCosmeticSelectors["youtube.com", default: []].append(contentsOf: ytSelectors)
                let simpleYTSelectors = ytSelectors.filter(isWebKitContentBlockerCSSCompatible)
                if !simpleYTSelectors.isEmpty {
                    appendCSSHide(simpleYTSelectors.joined(separator: ", "), ifDomains: ["*youtube.com"])
                }
            }
        }

        if settings.blockTrackers {
            for domain in defaultTrackerDomains {
                appendNetworkBlock(domain, thirdPartyOnly: true)
            }
        }

        if settings.blockAnnoyances {
            cosmeticSelectors.append(contentsOf: defaultAnnoyanceSelectors)
        }

        for item in parseCustomFilters(settings.customFilters) {
            switch item {
            case .globalCosmetic(let selector):
                cosmeticSelectors.append(selector)
            case .domainCosmetic(let domains, let selector):
                let activeDomains = domains.filter { d in
                    guard !settings.isDomainDisabled(d) else { return false }
                    let isYT = (d == "youtube.com" || d.hasSuffix(".youtube.com") || d == "youtu.be")
                    if isYT && selector.contains("#player-ads") {
                        return false
                    }
                    return true
                }
                guard !activeDomains.isEmpty else { continue }
                for d in activeDomains {
                    domainCosmeticSelectors[d, default: []].append(selector)
                }
                if isWebKitContentBlockerCSSCompatible(selector) {
                    appendCSSHide(selector, ifDomains: activeDomains.map { "*\($0)" })
                }
            case .networkBlock(let domainOrPath, let thirdPartyOnly):
                appendNetworkBlock(domainOrPath, thirdPartyOnly: thirdPartyOnly)
            }
        }

        if !cosmeticSelectors.isEmpty {
            let uniqueSelectors = deduplicatePreservingOrder(cosmeticSelectors)
            let nativeCompatible = uniqueSelectors.filter(isWebKitContentBlockerCSSCompatible)
            if !nativeCompatible.isEmpty {
                // Exclude YouTube from generic cosmetic selectors (.ad-container, .adsbygoogle, .ad-banner, etc.)
                // because YouTube injects hidden bait elements with those exact classes to detect ad blockers.
                appendCSSHide(nativeCompatible.joined(separator: ", "), extraUnlessDomains: ["*youtube.com", "*youtu.be"])
            }
            cosmeticSelectors = uniqueSelectors
        }

        let jsonData = (try? JSONSerialization.data(withJSONObject: rules, options: [])) ?? Data("[]".utf8)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "[]"

        return CompiledAdBlockRules(
            contentRuleListJSON: jsonString,
            cosmeticSelectors: cosmeticSelectors,
            domainCosmeticSelectors: domainCosmeticSelectors,
            ruleCount: rules.count
        )
    }

    // MARK: - User Script Generation

    /// Legacy combined script wrapper (retained for unit tests). Live tabs use the world-isolated
    /// `youtubePageUserScriptSource` (`.page`) + `generalCosmeticClientScriptSource` (`.defaultClient`)
    /// so `window.webkit.messageHandlers` is never exposed to websites.
    public static func cosmeticUserScriptSource(settings: AdBlockSettings, compiled: CompiledAdBlockRules) -> String {
        guard settings.isEnabled else { return "" }
        let yt = youtubePageUserScriptSource(settings: settings, compiled: compiled, eventChannel: "arch-adblock-yt")
        let general = generalCosmeticClientScriptSource(settings: settings, compiled: compiled, eventChannel: "arch-adblock-yt")
        return yt + "\n" + general
    }

    /// Runs 100% in `WKContentWorld.defaultClient` (completely invisible to page JS).
    /// Relays YouTube blocked counts from `eventChannel` and applies generic cosmetic filters on non-YouTube pages
    /// using an anonymous stylesheet + private `WeakSet` telemetry (writing zero `data-arch-*` attributes into the DOM).
    public static func generalCosmeticClientScriptSource(
        settings: AdBlockSettings,
        compiled: CompiledAdBlockRules,
        eventChannel: String
    ) -> String {
        guard settings.isEnabled else {
            return ""
        }

        let disabledJSON = encodeJSON(settings.normalizedDisabledDomains)
        let selectorsJSON = encodeJSON(compiled.cosmeticSelectors)
        let domainSelectorsJSON = encodeJSON(compiled.domainCosmeticSelectors)
        let channelJSON = encodeJSON(eventChannel)

        return """
        (function() {
            const host = (window.location.hostname || '').toLowerCase().replace(/^www\\./, '').replace(/\\.+$/, '');
            if (!host) return;

            const disabledDomains = \(disabledJSON);
            for (let i = 0; i < disabledDomains.length; i++) {
                const d = disabledDomains[i];
                if (host === d || host.endsWith('.' + d)) return;
            }

            let blockedCount = 0;
            function reportBlocked(delta) {
                if (delta <= 0) return;
                blockedCount += delta;
                try {
                    window.webkit?.messageHandlers?.archAdBlock?.postMessage({ blocked: blockedCount });
                } catch (_) {}
            }

            // Relay YouTube ad-block telemetry from .page without exposing window.webkit to .page
            const eventChannel = \(channelJSON);
            document.addEventListener(eventChannel, (e) => {
                try {
                    const parsed = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                    if (parsed && typeof parsed.blocked === 'number') {
                        blockedCount = Math.max(blockedCount, parsed.blocked);
                        window.webkit?.messageHandlers?.archAdBlock?.postMessage({ blocked: blockedCount });
                    }
                } catch (_) {}
            });

            const isYouTube = (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be');
            if (isYouTube) return;

            // =================================================================
            // General Cosmetic Filter Engine (DOM-attribute-free stealth mode)
            // =================================================================
            const globalSelectors = \(selectorsJSON);
            const domainMap = \(domainSelectorsJSON);
            let candidateSelectors = globalSelectors.slice();
            for (const [domain, sels] of Object.entries(domainMap)) {
                if (host === domain || host.endsWith('.' + domain)) {
                    candidateSelectors = candidateSelectors.concat(sels);
                }
            }
            if (candidateSelectors.length === 0) return;

            // Validate selectors with trailing `, _` so CSS EOF auto-closing cannot mask unclosed `[` or `(`
            function isValidCSSSelector(sel) {
                if (!sel || sel.includes('{') || sel.includes('}')) return false;
                try {
                    document.querySelector(sel + ', _');
                    return true;
                } catch (_) {
                    return false;
                }
            }

            let validSelectors = candidateSelectors;
            let combinedSelector = validSelectors.join(', ');
            if (!isValidCSSSelector(combinedSelector)) {
                validSelectors = candidateSelectors.filter(isValidCSSSelector);
                if (validSelectors.length === 0) return;
                combinedSelector = validSelectors.join(', ');
            }

            let styleNode = null;
            function ensureCosmeticStyle() {
                if (styleNode && styleNode.isConnected) return;
                const mount = document.head || document.documentElement;
                if (!mount) return;
                styleNode = document.createElement('style');
                styleNode.textContent = validSelectors.map((s) => `${s} { display: none !important; }`).join('\\n');
                mount.appendChild(styleNode);
            }

            const countedElements = new WeakSet();
            function sweep() {
                ensureCosmeticStyle();
                let newlyHidden = 0;
                try {
                    const nodes = document.querySelectorAll(combinedSelector);
                    for (const el of nodes) {
                        if (!countedElements.has(el)) {
                            countedElements.add(el);
                            newlyHidden++;
                        }
                    }
                } catch (_) {}
                if (newlyHidden > 0) {
                    reportBlocked(newlyHidden);
                }
            }

            ensureCosmeticStyle();
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', sweep, { once: true });
            } else {
                sweep();
            }

            let timer = null;
            const observer = new MutationObserver(() => {
                if (document.hidden || timer) return;
                timer = setTimeout(() => {
                    timer = null;
                    sweep();
                }, 250);
            });
            if (document.documentElement) {
                observer.observe(document.documentElement, { childList: true, subtree: true });
            }
            document.addEventListener('visibilitychange', () => {
                if (!document.hidden) sweep();
            }, { passive: true });
        })();
        """
    }

    @MainActor
    public static func compileContentRuleList(from settings: AdBlockSettings) async -> (WKContentRuleList?, CompiledAdBlockRules) {
        let compiled = buildRules(from: settings)
        guard settings.isEnabled, compiled.ruleCount > 0 else {
            return (nil, compiled)
        }

        let store = WKContentRuleListStore.default()
        let ruleList: WKContentRuleList? = await withCheckedContinuation { continuation in
            store?.compileContentRuleList(
                forIdentifier: ruleListIdentifier,
                encodedContentRuleList: compiled.contentRuleListJSON
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
        return (ruleList, compiled)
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
