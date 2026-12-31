import CryptoKit
import Foundation
@preconcurrency import WebKit

extension AdBlockEngine {
    private struct CompiledRuleManifest: Codable {
        let settingsFingerprint: String
        let listIdentifiers: [String]
        let cosmeticSelectors: [String]
        let domainCosmeticSelectors: [String: [String]]
        let ruleCount: Int
    }

    internal static func defaultManifestCacheURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return caches
            .appendingPathComponent("dev.arch.browser", isDirectory: true)
            .appendingPathComponent("adblock-manifest-\(ruleListIdentifier).json")
    }

    /// 起動時キャッシュの判定キー。ルールはコードと同梱リストから作るため、設定に加えて
    /// ビルドの識別子を含め、版を手で上げなくても作り直させる (#181)。
    internal static func settingsFingerprint(
        for settings: AdBlockSettings,
        buildStamp: String = currentBuildStamp
    ) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let settingsData = (try? encoder.encode(settings)) ?? Data()
        let payload = [
            ruleListIdentifier,
            String(decoding: settingsData, as: UTF8.self),
            buildStamp
        ].joined(separator: "|")
        return contentHash(of: payload)
    }

    internal static let currentBuildStamp = buildStamp(
        for: [Bundle.main.executableURL].compactMap { $0 } + BundledAdBlockLists.resourceURLs()
    )

    /// 中身は読まず、大きさと更新日時だけを見る（起動時に 15 MB の JSON を読まないため）。
    internal static func buildStamp(for files: [URL]) -> String {
        files.map { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            return "\(url.lastPathComponent):\(size):\(modified)"
        }
        .sorted()
        .joined(separator: ";")
    }

    private static func loadManifest(at url: URL, expectedFingerprint: String) -> CompiledRuleManifest? {
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(CompiledRuleManifest.self, from: data),
              manifest.settingsFingerprint == expectedFingerprint,
              !manifest.listIdentifiers.isEmpty else {
            return nil
        }
        return manifest
    }

    private static func saveManifest(_ manifest: CompiledRuleManifest, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(manifest) else { return }
        try? data.write(to: url, options: .atomic)
    }

    internal static let ruleListIdentifierPrefix = "dev.arch.adblocker.rules"

    private static func pruneObsoleteManifestFiles(keeping activeManifestURL: URL) {
        let dir = activeManifestURL.deletingLastPathComponent()
        let keepName = activeManifestURL.lastPathComponent
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files {
            let name = file.lastPathComponent
            if name.hasPrefix("adblock-manifest-\(ruleListIdentifierPrefix)"),
               name.hasSuffix(".json"),
               name != keepName {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// 現行設定で使われていない旧バージョン・旧ハッシュのコンパイル済みルールを
    /// WebKit ストアから削除し、ディスク肥大化とルックアップ負荷を抑える (#129)。
    @MainActor
    @discardableResult
    internal static func pruneStaleCompiledRuleLists(
        in store: WKContentRuleListStore,
        keepingIdentifiers: Set<String>
    ) async -> Int {
        guard !keepingIdentifiers.isEmpty else { return 0 }
        let available: [String] = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { identifiers in
                continuation.resume(returning: identifiers ?? [])
            }
        }
        let stale = available.filter { id in
            id.hasPrefix(ruleListIdentifierPrefix) && !keepingIdentifiers.contains(id)
        }
        guard !stale.isEmpty else { return 0 }
        var removedCount = 0
        for id in stale {
            let removed: Bool = await withCheckedContinuation { continuation in
                store.removeContentRuleList(forIdentifier: id) { error in
                    continuation.resume(returning: error == nil)
                }
            }
            if removed {
                removedCount += 1
            }
        }
        return removedCount
    }

    /// Builds the rules and compiles them into WebKit content rule
    /// lists. The rule build (~145k bundled rules) runs in a detached
    /// task so it never blocks the caller's thread — on the launch path
    /// this runs on the main actor's behalf, where the synchronous build
    /// used to stall the first window for seconds.
    ///
    /// When `preferFastManifestCache` is true (used by `BrowserStore` on
    /// launch), a persisted manifest keyed by `settingsFingerprint` lets
    /// subsequent launches look up every pre-compiled `WKContentRuleList`
    /// directly without re-parsing and re-serializing 15 MB of bundled
    /// JSON. If any cached list is missing from WebKit's store, it falls
    /// back transparently to a full build and refreshes the manifest.
    public static func compileContentRuleLists(
        from settings: AdBlockSettings,
        preferFastManifestCache: Bool = false,
        manifestCacheURL: URL? = nil
    ) async -> ([WKContentRuleList], CompiledAdBlockRules) {
        guard settings.isEnabled else {
            return ([], .empty)
        }
        guard let store = await MainActor.run(body: { WKContentRuleListStore.default() }) else {
            let compiled = await Task.detached(priority: .userInitiated) {
                buildRules(from: settings)
            }.value
            return ([], compiled)
        }

        let resolvedManifestURL = manifestCacheURL ?? defaultManifestCacheURL()
        let shouldPruneProductionStore = preferFastManifestCache && manifestCacheURL == nil
        let fingerprint = settingsFingerprint(for: settings)

        if preferFastManifestCache,
           let manifest = await Task.detached(priority: .userInitiated, operation: {
               loadManifest(at: resolvedManifestURL, expectedFingerprint: fingerprint)
           }).value {
            if let fastLists = await lookUpAllCachedLists(store: store, identifiers: manifest.listIdentifiers) {
                if shouldPruneProductionStore {
                    let keeping = Set(manifest.listIdentifiers)
                    Task(priority: .utility) { @MainActor in
                        if let defaultStore = WKContentRuleListStore.default() {
                            _ = await pruneStaleCompiledRuleLists(in: defaultStore, keepingIdentifiers: keeping)
                        }
                    }
                    Task.detached(priority: .utility) {
                        pruneObsoleteManifestFiles(keeping: resolvedManifestURL)
                    }
                }
                let fastCompiled = CompiledAdBlockRules(
                    contentRuleListJSONChunks: [],
                    cosmeticSelectors: manifest.cosmeticSelectors,
                    domainCosmeticSelectors: manifest.domainCosmeticSelectors,
                    ruleCount: manifest.ruleCount
                )
                return (fastLists, fastCompiled)
            }
        }

        let compiled = await Task.detached(priority: .userInitiated) {
            buildRules(from: settings)
        }.value
        guard compiled.ruleCount > 0 else {
            return ([], compiled)
        }

        var lists: [WKContentRuleList] = []
        for (index, chunkJSON) in compiled.contentRuleListJSONChunks.enumerated() {
            let chunkLists = await compileChunk(
                store: store,
                json: chunkJSON,
                identifier: "\(ruleListIdentifier).\(index).\(contentHash(of: chunkJSON))"
            )
            lists.append(contentsOf: chunkLists)
        }

        if preferFastManifestCache && !lists.isEmpty {
            let identifiers: [String] = await MainActor.run {
                lists.compactMap(\.identifier)
            }
            if identifiers.count == lists.count {
                let manifest = CompiledRuleManifest(
                    settingsFingerprint: fingerprint,
                    listIdentifiers: identifiers,
                    cosmeticSelectors: compiled.cosmeticSelectors,
                    domainCosmeticSelectors: compiled.domainCosmeticSelectors,
                    ruleCount: compiled.ruleCount
                )
                Task.detached(priority: .utility) {
                    saveManifest(manifest, to: resolvedManifestURL)
                    if shouldPruneProductionStore {
                        pruneObsoleteManifestFiles(keeping: resolvedManifestURL)
                    }
                }
                if shouldPruneProductionStore {
                    let keeping = Set(identifiers)
                    Task(priority: .utility) { @MainActor in
                        if let defaultStore = WKContentRuleListStore.default() {
                            _ = await pruneStaleCompiledRuleLists(in: defaultStore, keepingIdentifiers: keeping)
                        }
                    }
                }
            }
        }
        return (lists, compiled)
    }

    @MainActor
    private static func lookUpAllCachedLists(
        store: WKContentRuleListStore,
        identifiers: [String]
    ) async -> [WKContentRuleList]? {
        var resolved: [WKContentRuleList] = []
        resolved.reserveCapacity(identifiers.count)
        for id in identifiers {
            let list: WKContentRuleList? = await withCheckedContinuation { continuation in
                store.lookUpContentRuleList(forIdentifier: id) { list, _ in
                    continuation.resume(returning: list)
                }
            }
            guard let list else { return nil }
            resolved.append(list)
        }
        return resolved
    }

    /// Stable short hash of a chunk's JSON, used to key the compiled
    /// list in the store: identical content reuses the cached list,
    /// different content can never collide with a stale entry.
    private static func contentHash(of json: String) -> String {
        let digest = SHA256.hash(data: Data(json.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// Resolves one chunk to a compiled list, preferring the store's
    /// cached list for the chunk's identifier. If WebKit rejects the
    /// chunk as a whole, the rule set is bisected and each half retried,
    /// so one oversized or offending region cannot take down the entire
    /// list; a single rule that still fails on its own is dropped. The
    /// store's API is main-actor isolated in the SDK; the calls here
    /// only hand JSON to WebKit and await its completion, so this never
    /// holds the main thread for the duration of a compile.
    @MainActor
    private static func compileChunk(
        store: WKContentRuleListStore,
        json: String,
        identifier: String
    ) async -> [WKContentRuleList] {
        let cached: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let cached {
            return [cached]
        }
        let list: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let list {
            return [list]
        }
        guard let data = json.data(using: .utf8),
              let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              rules.count > 1 else {
            return []
        }
        let mid = rules.count / 2
        var results: [WKContentRuleList] = []
        for (suffix, half) in [("a", Array(rules[..<mid])), ("b", Array(rules[mid...]))] {
            guard let halfData = try? JSONSerialization.data(withJSONObject: half, options: []),
                  let halfJSON = String(data: halfData, encoding: .utf8) else {
                continue
            }
            let halfLists = await compileChunk(
                store: store,
                json: halfJSON,
                identifier: "\(identifier).\(suffix)"
            )
            results.append(contentsOf: halfLists)
        }
        return results
    }
}
