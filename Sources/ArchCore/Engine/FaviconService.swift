import AppKit
import CryptoKit
import Foundation
import SwiftUI

@MainActor
public final class FaviconCache {
    public static let shared = FaviconCache()

    private static let persistenceQueue = DispatchQueue(
        label: "dev.arch.favicon.persistence",
        qos: .utility
    )

    private struct CacheKey: Hashable, Sendable {
        let host: String
        let iconURLString: String?
        let isDark: Bool
    }

    /// NSImage は Sendable 適合が unavailable で、Task の結果としてそのまま持ち運べない。
    /// 生成も消費も MainActor 上でのみ行うため、unchecked で包んで受け渡す。
    private struct InFlightIconResult: @unchecked Sendable {
        let image: NSImage?
    }

    private let cacheDirectory: URL
    private let imagesDirectory: URL
    private let liveIconsManifestURL: URL

    private var images: [CacheKey: NSImage] = [:]
    private var accentColors: [CacheKey: Color] = [:]
    /// Live `<link rel="icon">` URLs reported directly from loaded WKWebView pages (highest fidelity),
    /// persisted to disk so redirect-heavy sites (e.g. Gmail) keep their true icon across restarts.
    private var liveIconURLsByHost: [String: URL] = [:]
    private var inFlight: [CacheKey: Task<InFlightIconResult, Never>] = [:]
    private var activeNetworkFetchCount: Int = 0
    private var networkFetchWaiters: [CheckedContinuation<Void, Never>] = []
    private static let maxConcurrentNetworkFetches = 4
    public private(set) var revision: Int = 0

    public init(cacheDirectory: URL? = nil) {
        let resolvedDir = cacheDirectory ?? Self.defaultCacheDirectory()
        self.cacheDirectory = resolvedDir
        self.imagesDirectory = resolvedDir.appendingPathComponent("images", isDirectory: true)
        self.liveIconsManifestURL = resolvedDir.appendingPathComponent("live-icons.json")
        self.liveIconURLsByHost = Self.loadLiveIconManifest(from: liveIconsManifestURL)
    }

    private static func defaultCacheDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Arch", isDirectory: true)
            .appendingPathComponent("favicons", isDirectory: true)
    }

    public func liveIconURL(forHost rawHost: String) -> URL? {
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return nil }
        return liveIconURLsByHost[host]
    }

    private func normalizedKey(host rawHost: String, iconURL: URL?, isDarkBackground: Bool) -> CacheKey {
        let host = rawHost.lowercased()
        let effectiveURL = iconURL ?? liveIconURLsByHost[host]
        return CacheKey(host: host, iconURLString: effectiveURL?.absoluteString, isDark: isDarkBackground)
    }

    nonisolated private static func diskFileURL(
        in imagesDirectory: URL,
        forCacheIdentifier identifier: String
    ) -> URL {
        let digest = SHA256.hash(data: Data(identifier.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return imagesDirectory.appendingPathComponent("\(hex).png")
    }

    private func diskFileURL(forCacheIdentifier identifier: String) -> URL {
        Self.diskFileURL(in: imagesDirectory, forCacheIdentifier: identifier)
    }

    private func diskIdentifier(for key: CacheKey) -> String {
        if let iconURLString = key.iconURLString, !iconURLString.isEmpty {
            return "url:\(iconURLString)|dark:\(key.isDark ? 1 : 0)|v2"
        }
        return "host:\(key.host)|dark:\(key.isDark ? 1 : 0)|v2"
    }

    private func loadDiskImage(for key: CacheKey) -> NSImage? {
        let fileURL = diskFileURL(forCacheIdentifier: diskIdentifier(for: key))
        guard let data = try? Data(contentsOf: fileURL),
              let image = NSImage(data: data),
              image.size.width > 1, image.size.height > 1 else {
            return nil
        }
        return image
    }

    /// Loads a cached favicon PNG off `@MainActor` so scrolling or opening history never blocks UI rendering (#145).
    private func loadDiskImageAsync(for key: CacheKey) async -> NSImage? {
        let dir = imagesDirectory
        let identifier = diskIdentifier(for: key)
        let loaded = await Task.detached(priority: .utility) { () -> InFlightIconResult in
            let fileURL = Self.diskFileURL(in: dir, forCacheIdentifier: identifier)
            guard let data = try? Data(contentsOf: fileURL),
                  let image = NSImage(data: data),
                  image.size.width > 1, image.size.height > 1 else {
                return InFlightIconResult(image: nil)
            }
            return InFlightIconResult(image: image)
        }.value
        return loaded.image
    }

    private func acquireNetworkSlot() async {
        if activeNetworkFetchCount < Self.maxConcurrentNetworkFetches {
            activeNetworkFetchCount += 1
            return
        }
        await withCheckedContinuation { cont in
            networkFetchWaiters.append(cont)
        }
    }

    private func releaseNetworkSlot() {
        if !networkFetchWaiters.isEmpty {
            let next = networkFetchWaiters.removeFirst()
            next.resume()
        } else {
            activeNetworkFetchCount = max(0, activeNetworkFetchCount - 1)
        }
    }

    private func saveDiskImage(_ image: NSImage, for key: CacheKey) {
        let dir = imagesDirectory
        let fileURL = diskFileURL(forCacheIdentifier: diskIdentifier(for: key))
        let boxed = InFlightIconResult(image: image)
        Self.persistenceQueue.async {
            guard let img = boxed.image, let pngData = Self.encodePNG(img) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? pngData.write(to: fileURL, options: .atomic)
        }
    }

    private func removeHostFallbackDiskImages(forHost host: String) {
        let darkURL = diskFileURL(forCacheIdentifier: "host:\(host)|dark:1|v2")
        let lightURL = diskFileURL(forCacheIdentifier: "host:\(host)|dark:0|v2")
        Self.persistenceQueue.async {
            try? FileManager.default.removeItem(at: darkURL)
            try? FileManager.default.removeItem(at: lightURL)
        }
    }

    nonisolated private static func encodePNG(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    private static func loadLiveIconManifest(from url: URL) -> [String: URL] {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var result: [String: URL] = [:]
        for (host, href) in raw {
            if let parsed = URL(string: href) {
                result[host.lowercased()] = parsed
            }
        }
        return result
    }

    private func persistLiveIconManifest() {
        let snapshot = liveIconURLsByHost.mapValues(\.absoluteString)
        let dir = cacheDirectory
        let url = liveIconsManifestURL
        Self.persistenceQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Rejects HTML `<link rel="icon">` results when an unauthenticated request redirected to a different host
    /// (e.g. `mail.google.com` or `gmail.com` redirecting to `accounts.google.com` sign-in), preventing login-page
    /// favicons from overwriting the real site icon.
    public static func shouldAcceptHTMLIconDiscovery(requestedURL: URL, finalURL: URL) -> Bool {
        guard let requestedHost = URLResolver.host(for: requestedURL),
              let finalHost = URLResolver.host(for: finalURL) else {
            return false
        }
        return requestedHost == finalHost
    }

    /// Non-blocking O(1) memory-only cache lookup safe to call inside SwiftUI `body` (#145).
    public func memoryCachedImage(forHost host: String, iconURL: URL? = nil, isDarkBackground: Bool) -> NSImage? {
        let key = normalizedKey(host: host, iconURL: iconURL, isDarkBackground: isDarkBackground)
        return images[key]
    }

    /// ネットワーク通信を一切行わず、ディスクキャッシュ済み Favicon のみをバックグラウンド並列で
    /// メモリへ先読みし、履歴ドロワー展開 1 フレーム目のアイコン即描画を実現する (#157)。
    public func warmMemoryCacheFromDisk(forHosts hosts: [String], isDarkBackground: Bool) async {
        var missing: [(key: CacheKey, identifier: String)] = []
        missing.reserveCapacity(hosts.count)
        for rawHost in hosts {
            let host = rawHost.lowercased()
            guard !host.isEmpty else { continue }
            let key = normalizedKey(host: host, iconURL: nil, isDarkBackground: isDarkBackground)
            if images[key] != nil { continue }
            missing.append((key: key, identifier: diskIdentifier(for: key)))
        }
        guard !missing.isEmpty else { return }

        let dir = imagesDirectory
        let maxConcurrency = 6
        let loadedPairs = await withTaskGroup(of: (CacheKey, InFlightIconResult)?.self) { group in
            var results: [(CacheKey, InFlightIconResult)] = []
            results.reserveCapacity(missing.count)
            var nextIdx = 0

            for _ in 0..<min(maxConcurrency, missing.count) {
                let entry = missing[nextIdx]
                nextIdx += 1
                group.addTask(priority: .utility) {
                    let fileURL = Self.diskFileURL(in: dir, forCacheIdentifier: entry.identifier)
                    guard let data = try? Data(contentsOf: fileURL),
                          let image = NSImage(data: data),
                          image.size.width > 1, image.size.height > 1 else {
                        return nil
                    }
                    return (entry.key, InFlightIconResult(image: image))
                }
            }

            while let pair = await group.next() {
                if Task.isCancelled { break }
                if let pair {
                    results.append(pair)
                }
                if nextIdx < missing.count {
                    let entry = missing[nextIdx]
                    nextIdx += 1
                    group.addTask(priority: .utility) {
                        let fileURL = Self.diskFileURL(in: dir, forCacheIdentifier: entry.identifier)
                        guard let data = try? Data(contentsOf: fileURL),
                              let image = NSImage(data: data),
                              image.size.width > 1, image.size.height > 1 else {
                            return nil
                        }
                        return (entry.key, InFlightIconResult(image: image))
                    }
                }
            }
            return results
        }

        guard !Task.isCancelled else { return }
        for (key, boxed) in loadedPairs {
            if images[key] == nil, let img = boxed.image {
                images[key] = img
            }
        }
    }

    public func cachedImage(forHost host: String, iconURL: URL? = nil, isDarkBackground: Bool) -> NSImage? {
        let key = normalizedKey(host: host, iconURL: iconURL, isDarkBackground: isDarkBackground)
        if let mem = images[key] {
            return mem
        }
        if let disk = loadDiskImage(for: key) {
            images[key] = disk
            return disk
        }
        return nil
    }

    public func accentColor(forHost host: String, iconURL: URL? = nil, isDarkBackground: Bool) -> Color? {
        let key = normalizedKey(host: host, iconURL: iconURL, isDarkBackground: isDarkBackground)
        if let cached = accentColors[key] {
            return cached
        }
        if let img = cachedImage(forHost: host, iconURL: iconURL, isDarkBackground: isDarkBackground),
           let extracted = FaviconImageProcessor.dominantAccentColor(from: img, isDarkBackground: isDarkBackground) {
            accentColors[key] = extracted
            return extracted
        }
        return nil
    }

    /// Called by ManagedWebTab whenever the live webpage exposes or dynamically updates its `<link rel="icon">` (e.g. GitHub's `favicon-dark.svg`, Gmail's `favicon_gmail_*.ico`).
    public func registerLiveIconURL(_ iconURL: URL, forHost rawHost: String) {
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return }
        if liveIconURLsByHost[host] == iconURL { return }
        liveIconURLsByHost[host] = iconURL
        persistLiveIconManifest()
        // Invalidate previous host-level cached images so FaviconView refreshes with the live icon
        images = images.filter { $0.key.host != host || $0.key.iconURLString == iconURL.absoluteString }
        accentColors = accentColors.filter { $0.key.host != host || $0.key.iconURLString == iconURL.absoluteString }
        removeHostFallbackDiskImages(forHost: host)
        revision += 1
        NotificationCenter.default.post(name: .archFaviconDidUpdate, object: host)
    }

    /// Flushes pending disk writes (used by tests and clean shutdown).
    public func flushPersistence() {
        Self.persistenceQueue.sync {}
    }

    public func loadImage(forHost rawHost: String, iconURL: URL? = nil, isDarkBackground: Bool) async -> NSImage? {
        let host = rawHost.lowercased()
        let key = normalizedKey(host: host, iconURL: iconURL, isDarkBackground: isDarkBackground)
        if let mem = images[key] {
            return mem
        }
        if let existing = inFlight[key] {
            return await existing.value.image
        }

        // Check on-disk cache off the main actor so scrolling/opening history never stalls UI (#145).
        if let disk = await loadDiskImageAsync(for: key) {
            images[key] = disk
            return disk
        }

        let hasDirectIconURL = (key.iconURLString != nil)
        if !hasDirectIconURL && (host.isEmpty || host == "localhost" || host.hasPrefix("127.") || host.hasPrefix("0.")) {
            return nil
        }

        if let existing = inFlight[key] {
            return await existing.value.image
        }

        let effectiveIconURL = iconURL ?? liveIconURLsByHost[host]

        let task = Task<InFlightIconResult, Never> { @MainActor in
            await self.acquireNetworkSlot()
            defer { self.releaseNetworkSlot() }

            // 1. Live DOM-reported or per-tab persisted `<link rel="icon">` URL (exact same source as Arc/Zen!)
            if let effectiveIconURL,
               let img = await self.fetchAndRenderIcon(url: effectiveIconURL, isDarkBackground: isDarkBackground) {
                return InFlightIconResult(image: img)
            }

            if host.isEmpty || host == "localhost" || host.hasPrefix("127.") || host.hasPrefix("0.") {
                return InFlightIconResult(image: nil)
            }

            // 2. Fetch page HTML `<head>` directly and parse `<link rel="icon">` (SVG/PNG with dark media query)
            if let pageURL = URL(string: "https://\(host)/") {
                let htmlIcons = await self.discoverIconsFromPageHTML(pageURL: pageURL, isDarkBackground: isDarkBackground)
                for candidateURL in htmlIcons.prefix(4) {
                    if let img = await self.fetchAndRenderIcon(url: candidateURL, isDarkBackground: isDarkBackground) {
                        return InFlightIconResult(image: img)
                    }
                }

                // 3. Direct site `/favicon.ico`
                if let directICO = URL(string: "https://\(host)/favicon.ico"),
                   let img = await self.fetchAndRenderIcon(url: directICO, isDarkBackground: isDarkBackground) {
                    return InFlightIconResult(image: img)
                }
            }

            // 4. Last-resort external fallbacks (DuckDuckGo transparent ICO first, then Google S2)
            if let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                let fallbacks = [
                    "https://icons.duckduckgo.com/ip3/\(encoded).ico",
                    "https://www.google.com/s2/favicons?sz=128&domain=\(encoded)"
                ]
                for str in fallbacks {
                    if let url = URL(string: str),
                       let img = await self.fetchAndRenderIcon(url: url, isDarkBackground: isDarkBackground) {
                        return InFlightIconResult(image: img)
                    }
                }
            }

            return InFlightIconResult(image: nil)
        }

        inFlight[key] = task
        let result = await task.value.image
        inFlight[key] = nil
        if let result {
            images[key] = result
            saveDiskImage(result, for: key)
            let boxed = InFlightIconResult(image: result)
            let extracted = await Task.detached(priority: .utility) { () -> Color? in
                guard let img = boxed.image else { return nil }
                return FaviconImageProcessor.dominantAccentColor(from: img, isDarkBackground: isDarkBackground)
            }.value
            if let extracted {
                accentColors[key] = extracted
                NotificationCenter.default.post(name: .archFaviconDidUpdate, object: host)
            }
        }
        return result
    }

    private func discoverIconsFromPageHTML(pageURL: URL, isDarkBackground: Bool) async -> [URL] {
        var request = URLRequest(url: pageURL)
        request.timeoutInterval = 5
        request.setValue(MediaCompatibility.safariCompatibleUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.archIsolated.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }
        let finalBase = http.url ?? pageURL
        guard Self.shouldAcceptHTMLIconDiscovery(requestedURL: pageURL, finalURL: finalBase) else {
            return []
        }
        return await Task.detached(priority: .utility) {
            // Only inspect first 64KB of HTML off @MainActor to keep scrolling smooth (#157)
            let slice = data.prefix(65536)
            let html = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? ""
            return FaviconImageProcessor.extractIconURLs(fromHTML: html, baseURL: finalBase, isDarkBackground: isDarkBackground)
        }.value
    }

    private func fetchAndRenderIcon(url: URL, isDarkBackground: Bool) async -> NSImage? {
        // ページが指定した URL なので、Web 以外（`file:` など）は読まない。
        guard ManagedWebTab.isWebNavigationURL(url) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue(MediaCompatibility.safariCompatibleUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.archIsolated.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }

        let mime = http.mimeType?.lowercased() ?? ""
        let isSVG = mime.contains("svg")
            || url.pathExtension.lowercased() == "svg"
            || (String(data: data.prefix(256), encoding: .utf8)?.lowercased().contains("<svg") == true)

        if isSVG {
            if let rendered = await OffscreenSVGRenderer.shared.render(svgData: data, isDarkBackground: isDarkBackground) {
                let boxed = InFlightIconResult(image: rendered)
                return await Task.detached(priority: .utility) { () -> InFlightIconResult in
                    guard let img = boxed.image else { return InFlightIconResult(image: nil) }
                    return InFlightIconResult(image: FaviconImageProcessor.adapt(img, isDarkBackground: isDarkBackground))
                }.value.image
            }
            return nil
        }

        return await Task.detached(priority: .utility) { () -> InFlightIconResult in
            guard let image = NSImage(data: data), image.size.width > 1, image.size.height > 1 else {
                return InFlightIconResult(image: nil)
            }
            return InFlightIconResult(image: FaviconImageProcessor.adapt(image, isDarkBackground: isDarkBackground))
        }.value.image
    }
}

public extension Notification.Name {
    static let archFaviconDidUpdate = Notification.Name("dev.arch.faviconDidUpdate")
}
