import Foundation

public struct AdBlockSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var blockAds: Bool
    public var blockTrackers: Bool
    public var blockAnnoyances: Bool
    public var disabledDomains: Set<String>
    /// Simple uBlock/ABP-style custom rules (one per line):
    /// - `||ads.example.com^` -> block domain
    /// - `##.ad-banner` -> hide CSS selector
    /// - `example.com##.promo` -> hide CSS selector on specific domain
    /// - `! comment` -> ignored
    public var customFilters: String

    public init(
        isEnabled: Bool = true,
        blockAds: Bool = true,
        blockTrackers: Bool = true,
        blockAnnoyances: Bool = true,
        disabledDomains: Set<String> = [],
        customFilters: String = """
        ! Custom filters (uBlock / ABP style)
        ! Example: ||doubleclick.net^
        ! Example: ##.sponsored-content
        """
    ) {
        self.isEnabled = isEnabled
        self.blockAds = blockAds
        self.blockTrackers = blockTrackers
        self.blockAnnoyances = blockAnnoyances
        self.disabledDomains = disabledDomains
        self.customFilters = customFilters
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, blockAds, blockTrackers, blockAnnoyances, disabledDomains, customFilters
    }

    /// Custom decoder so a state.json written before a field existed (or by a build
    /// that has since dropped a field) still loads, with each missing field falling
    /// back to its default instead of failing the whole state decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AdBlockSettings()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        blockAds = try c.decodeIfPresent(Bool.self, forKey: .blockAds) ?? defaults.blockAds
        blockTrackers = try c.decodeIfPresent(Bool.self, forKey: .blockTrackers) ?? defaults.blockTrackers
        blockAnnoyances = try c.decodeIfPresent(Bool.self, forKey: .blockAnnoyances) ?? defaults.blockAnnoyances
        disabledDomains = try c.decodeIfPresent(Set<String>.self, forKey: .disabledDomains) ?? defaults.disabledDomains
        customFilters = try c.decodeIfPresent(String.self, forKey: .customFilters) ?? defaults.customFilters
    }

    public static func normalizeHost(_ rawHost: String?) -> String {
        guard var clean = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !clean.isEmpty else {
            return ""
        }
        if clean.hasPrefix("www.") {
            clean = String(clean.dropFirst(4))
        }
        while clean.hasSuffix(".") {
            clean.removeLast()
        }
        return clean
    }

    public var normalizedDisabledDomains: [String] {
        Array(
            Set(
                disabledDomains
                    .map { Self.normalizeHost($0) }
                    .filter { !$0.isEmpty && $0.allSatisfy(\.isASCII) }
            )
        ).sorted()
    }

    public func isDomainDisabled(_ rawHost: String?) -> Bool {
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else { return false }
        for disabled in disabledDomains {
            let d = Self.normalizeHost(disabled)
            guard !d.isEmpty else { continue }
            if host == d || host.hasSuffix("." + d) {
                return true
            }
        }
        return false
    }

    public func isActive(forHost host: String?) -> Bool {
        guard isEnabled else { return false }
        let clean = Self.normalizeHost(host)
        guard !clean.isEmpty else { return true }
        return !isDomainDisabled(clean)
    }
}
