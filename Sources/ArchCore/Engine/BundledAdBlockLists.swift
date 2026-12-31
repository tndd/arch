import Foundation

/// Filter lists converted at build time by `scripts/convert_adblock_lists.py`
/// and bundled under `Resources/AdBlock/` (EasyList, EasyPrivacy, Fanboy
/// Annoyances, and the Japanese supplement files in `scripts/adblock/`).
/// Parsed lazily, once, and cached; `AdBlockEngine.buildRules` layers the
/// user's own settings (disabled domains, custom filters, toggles) on top.
public enum BundledAdBlockLists {
    public struct CosmeticSet: Sendable {
        public let global: [String]
        public let domains: [String: [String]]

        public static let empty = CosmeticSet(global: [], domains: [:])
    }

    private final class Cache: @unchecked Sendable {
        var networkRules: [String: [[String: Any]]] = [:]
        var cosmeticSets: [String: CosmeticSet] = [:]
        let lock = NSLock()
    }

    private static let cache = Cache()

    /// 同梱リストのファイル一覧（起動時キャッシュの作り直し判定に使う）。
    internal static func resourceURLs() -> [URL] {
        let enumerator = FileManager.default.enumerator(at: Bundle.module.bundleURL, includingPropertiesForKeys: nil)
        return (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
    }

    private static func resourceData(_ name: String) -> Data? {
        if let url = Bundle.module.url(
            forResource: name,
            withExtension: "json",
            subdirectory: "AdBlock"
        ) {
            return try? Data(contentsOf: url)
        }
        // Fallback: locate the file anywhere inside the module bundle.
        // SwiftPM's processed-resource layout (whether the AdBlock
        // subdirectory survives, and where the bundle lands for test
        // processes) differs across toolchains, so match by file name
        // instead of assuming one fixed path.
        let fileName = "\(name).json"
        guard let enumerator = FileManager.default.enumerator(
            at: Bundle.module.bundleURL,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == fileName {
            return try? Data(contentsOf: url)
        }
        return nil
    }

    /// WebKit content rules converted from the named list
    /// (`<name>-webkit.json`), in converter output order.
    public static func networkRules(_ name: String) -> [[String: Any]] {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let cached = cache.networkRules[name] {
            return cached
        }
        var parsed: [[String: Any]] = []
        if let data = resourceData("\(name)-webkit"),
           let object = try? JSONSerialization.jsonObject(with: data),
           let rules = object as? [[String: Any]] {
            parsed = rules
        }
        cache.networkRules[name] = parsed
        return parsed
    }

    /// Cosmetic selectors converted from the named list
    /// (`<name>-cosmetic.json`).
    public static func cosmetic(_ name: String) -> CosmeticSet {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let cached = cache.cosmeticSets[name] {
            return cached
        }
        var parsed = CosmeticSet.empty
        if let data = resourceData("\(name)-cosmetic"),
           let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any] {
            let global = dict["global"] as? [String] ?? []
            let domains = dict["domains"] as? [String: [String]] ?? [:]
            parsed = CosmeticSet(global: global, domains: domains)
        }
        cache.cosmeticSets[name] = parsed
        return parsed
    }
}
