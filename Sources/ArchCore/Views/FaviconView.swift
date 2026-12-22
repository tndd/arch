import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import SwiftUI
@preconcurrency import WebKit

/// Renders SVG favicon data cleanly at Retina resolution (128x128) using a lazily created offscreen WKWebView
/// that tears itself down after 5 seconds of inactivity so it never permanently keeps an extra WebContent process alive.
@MainActor
private final class OffscreenSVGRenderer: NSObject, WKNavigationDelegate {
    static let shared = OffscreenSVGRenderer()

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Never>?
    private var loadTimeoutTask: Task<Void, Never>?
    private var isBusy = false
    private var waitQueue: [CheckedContinuation<Void, Never>] = []
    private var idleTeardownTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    private func obtainWebView() -> WKWebView {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let webView {
            return webView
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = self
        self.webView = wv
        return wv
    }

    private func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, !self.isBusy, self.waitQueue.isEmpty else { return }
            self.teardownWebView()
        }
    }

    private func teardownWebView() {
        guard let wv = webView else { return }
        wv.stopLoading()
        wv.navigationDelegate = nil
        webView = nil
    }

    private func acquireLock() async {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { cont in
            waitQueue.append(cont)
        }
    }

    private func releaseLock() {
        if !waitQueue.isEmpty {
            let next = waitQueue.removeFirst()
            next.resume()
        } else {
            isBusy = false
            scheduleIdleTeardown()
        }
    }

    func render(svgData: Data, isDarkBackground: Bool) async -> NSImage? {
        guard let svgString = String(data: svgData, encoding: .utf8),
              svgString.lowercased().contains("<svg") else {
            return nil
        }

        await acquireLock()
        defer { releaseLock() }

        let wv = obtainWebView()
        wv.appearance = NSAppearance(named: isDarkBackground ? .darkAqua : .aqua)

        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
            html, body {
                margin: 0;
                padding: 0;
                width: 64px;
                height: 64px;
                background: transparent !important;
                overflow: hidden;
                display: flex;
                align-items: center;
                justify-content: center;
            }
            svg {
                width: 56px;
                height: 56px;
                max-width: 56px;
                max-height: 56px;
                display: block;
            }
        </style>
        </head>
        <body>\(svgString)</body>
        </html>
        """

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
            self.loadTimeoutTask?.cancel()
            self.loadTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.finishCurrentLoad()
            }
            _ = WebKitSPI.performSafely("OffscreenSVG.loadHTML") {
                wv.loadHTMLString(html, baseURL: nil)
            }
        }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        snapConfig.snapshotWidth = 128

        return try? await wv.takeSnapshot(configuration: snapConfig)
    }

    private func finishCurrentLoad() {
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if let cont = continuation {
            continuation = nil
            cont.resume()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishCurrentLoad()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishCurrentLoad()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishCurrentLoad()
    }
}

/// Inspects genuine transparent favicons and adapts ONLY dark monochrome transparent glyphs
/// (e.g. GitHub's `#24292E` SVG before JS swaps it, X, OpenAI, Vercel) to crisp white on dark themes
/// by preserving the exact antialiased alpha channel — zero jagged cutout artifacts.
public enum FaviconImageProcessor {
    public struct ImageProfile: Sendable {
        public let hasTransparentEdges: Bool
        public let isMonochrome: Bool
        public let averageLuminance: Double
        public let transparentPixelRatio: Double
        public let brightPixelRatio: Double
        public let darkPixelRatio: Double
        public let edgeLuminance: Double
    }

    public static func analyze(_ image: NSImage) -> ImageProfile? {
        let dim = 64
        guard let rgba = renderToRGBA(image: image, width: dim, height: dim) else { return nil }

        let cornerCoords = [(0, 0), (dim - 1, 0), (0, dim - 1), (dim - 1, dim - 1)]
        let transparentCorners = cornerCoords.reduce(0) { count, pt in
            let a = rgba[(pt.1 * dim + pt.0) * 4 + 3]
            return count + (a < 25 ? 1 : 0)
        }

        var satSum: Double = 0
        var lumSum: Double = 0
        var weightSum: Double = 0
        var transparentCount: Double = 0
        var brightWeight: Double = 0
        var darkWeight: Double = 0
        var edgeLumSum: Double = 0
        var edgeWeightSum: Double = 0

        for y in 0..<dim {
            for x in 0..<dim {
                let idx = (y * dim + x) * 4
                let a = Double(rgba[idx + 3]) / 255.0
                if a < 0.15 {
                    transparentCount += 1
                    continue
                }
                let r = Double(rgba[idx])
                let g = Double(rgba[idx + 1])
                let b = Double(rgba[idx + 2])
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                // Use absolute chroma (max-min)/255 rather than HSV saturation so dark slates like GitHub #24292E are recognized as monochrome
                let chroma = (maxC - minC) / 255.0
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                satSum += chroma * a
                lumSum += lum * a
                weightSum += a
                if lum > 150 { brightWeight += a }
                if lum < 75 { darkWeight += a }
                if x <= 1 || x >= dim - 2 || y <= 1 || y >= dim - 2 {
                    edgeLumSum += lum * a
                    edgeWeightSum += a
                }
            }
        }

        let totalPixels = Double(dim * dim)
        let avgChroma = weightSum > 0 ? satSum / weightSum : 0
        let avgLum = weightSum > 0 ? lumSum / weightSum : 128
        let transparentRatio = transparentCount / totalPixels
        let brightRatio = weightSum > 0 ? brightWeight / weightSum : 0
        let darkRatio = weightSum > 0 ? darkWeight / weightSum : 0
        let edgeLum = edgeWeightSum > 0 ? edgeLumSum / edgeWeightSum : avgLum

        return ImageProfile(
            hasTransparentEdges: transparentCorners >= 3,
            isMonochrome: avgChroma < 0.12,
            averageLuminance: avgLum,
            transparentPixelRatio: transparentRatio,
            brightPixelRatio: brightRatio,
            darkPixelRatio: darkRatio,
            edgeLuminance: edgeLum
        )
    }

    /// Extracts the dominant brand accent color from a favicon (used for Arc-style selected Favorite tile borders).
    /// Returns `nil` for monochrome/achromatic icons (e.g., black/white logos like ChatGPT/GitHub) so callers
    /// can cleanly fall back to a neutral light/dark accent border.
    public static func dominantAccentColor(from image: NSImage, isDarkBackground: Bool) -> Color? {
        let dim = 48
        guard let rgba = renderToRGBA(image: image, width: dim, height: dim) else { return nil }

        let binCount = 24
        var binWeight = [Double](repeating: 0, count: binCount)
        var binR = [Double](repeating: 0, count: binCount)
        var binG = [Double](repeating: 0, count: binCount)
        var binB = [Double](repeating: 0, count: binCount)
        var totalOpaquePixels: Double = 0

        for i in 0..<(dim * dim) {
            let idx = i * 4
            let a = Double(rgba[idx + 3]) / 255.0
            if a < 0.35 { continue }
            totalOpaquePixels += a

            let r = Double(rgba[idx]) / 255.0
            let g = Double(rgba[idx + 1]) / 255.0
            let b = Double(rgba[idx + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 0.001 ? (delta / maxC) : 0
            let val = maxC

            // Ignore neutral whites/grays/blacks
            if sat < 0.22 || val < 0.14 || delta < 0.10 { continue }

            var hue: Double = 0
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == g {
                hue = ((b - r) / delta) + 2.0
            } else {
                hue = ((r - g) / delta) + 4.0
            }
            hue *= 60.0
            if hue < 0 { hue += 360.0 }

            let bin = min(binCount - 1, max(0, Int(hue / (360.0 / Double(binCount)))))
            let w = a * (0.35 + sat * sat) * (0.35 + 0.65 * val)
            binWeight[bin] += w
            binR[bin] += r * w
            binG[bin] += g * w
            binB[bin] += b * w
        }

        guard totalOpaquePixels > 4 else { return nil }
        var bestBin = -1
        var bestWeight: Double = 0
        for b in 0..<binCount {
            if binWeight[b] > bestWeight {
                bestWeight = binWeight[b]
                bestBin = b
            }
        }

        // Require meaningful chromatic presence so monochrome icons stay neutral
        guard bestBin >= 0, bestWeight > max(2.0, totalOpaquePixels * 0.04) else {
            return nil
        }

        let avgR = binR[bestBin] / bestWeight
        let avgG = binG[bestBin] / bestWeight
        let avgB = binB[bestBin] / bestWeight

        let nsColor = NSColor(srgbRed: avgR, green: avgG, blue: avgB, alpha: 1.0)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var br: CGFloat = 0
        var alpha: CGFloat = 1
        nsColor.getHue(&h, saturation: &s, brightness: &br, alpha: &alpha)

        // Harmonize into Arc's luminous pastel-vivid border tone
        let tunedSat: CGFloat
        let tunedBri: CGFloat
        if isDarkBackground {
            tunedSat = min(0.76, max(0.54, s * 0.82))
            tunedBri = min(1.0, max(0.88, br + 0.18))
        } else {
            tunedSat = min(0.82, max(0.52, s * 0.88))
            tunedBri = min(0.76, max(0.50, br * 0.85))
        }

        let tuned = NSColor(hue: h, saturation: tunedSat, brightness: tunedBri, alpha: 1.0)
        return Color(nsColor: tuned)
    }

    /// Cleanly adapts low-contrast monochrome favicons (e.g. ChatGPT, GitHub, Vercel, X) so dark logos
    /// remain legible on dark surfaces and white logos remain legible on light surfaces.
    public static func adapt(_ image: NSImage, isDarkBackground: Bool) -> NSImage {
        guard let profile = analyze(image) else { return image }
        guard profile.isMonochrome else { return image }

        let hasTransparentBackdrop = profile.hasTransparentEdges || profile.transparentPixelRatio >= 0.12

        if hasTransparentBackdrop {
            // Transparent dark glyph on dark background -> crisp off-white preserving alpha
            if isDarkBackground && profile.averageLuminance < 100 && profile.brightPixelRatio < 0.25 {
                return tintPreservingAlpha(image, color: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)) ?? image
            }
            // Transparent light/white glyph on light background -> crisp dark ink preserving alpha
            if !isDarkBackground && profile.averageLuminance > 180 && profile.darkPixelRatio < 0.25 {
                return tintPreservingAlpha(image, color: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1.0)) ?? image
            }
            return image
        }

        // Opaque monochrome icon whose pixels blend into the theme background (no internal high-contrast glyph)
        if isDarkBackground && profile.averageLuminance < 75 && profile.edgeLuminance < 65 && profile.brightPixelRatio < 0.08 {
            return invertRGBPreservingAlpha(image) ?? image
        }
        if !isDarkBackground && profile.averageLuminance > 210 && profile.edgeLuminance > 200 && profile.darkPixelRatio < 0.08 {
            return invertRGBPreservingAlpha(image) ?? image
        }

        return image
    }

    private static func invertRGBPreservingAlpha(_ image: NSImage) -> NSImage? {
        let dim = 64
        guard var rgba = renderToRGBA(image: image, width: dim, height: dim) else { return nil }
        for i in 0..<(dim * dim) {
            let idx = i * 4
            let a = Int(rgba[idx + 3])
            guard a > 0 else { continue }
            let invR = 255 - Int(rgba[idx])
            let invG = 255 - Int(rgba[idx + 1])
            let invB = 255 - Int(rgba[idx + 2])
            // Re-premultiply for premultipliedLast CGContext
            rgba[idx] = UInt8((invR * a) / 255)
            rgba[idx + 1] = UInt8((invG * a) / 255)
            rgba[idx + 2] = UInt8((invB * a) / 255)
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let outCG = ctx.makeImage() else {
            return nil
        }
        return NSImage(cgImage: outCG, size: NSSize(width: dim, height: dim))
    }

    /// Extracts `<link rel="...icon...">` candidates from HTML `<head>`, prioritizing
    /// dark-theme media matches and SVG/high-res PNGs over legacy ICOs.
    public static func extractIconURLs(fromHTML html: String, baseURL: URL, isDarkBackground: Bool) -> [URL] {
        let headEnd = html.range(of: "</head>", options: .caseInsensitive)?.upperBound ?? html.endIndex
        let head = String(html[..<headEnd])

        let linkPattern = #"<link\b[^>]*>"#
        guard let linkRegex = try? NSRegularExpression(pattern: linkPattern, options: [.caseInsensitive]) else {
            return []
        }

        struct Candidate {
            let url: URL
            let score: Int
        }

        var candidates: [Candidate] = []
        let nsHead = head as NSString
        let matches = linkRegex.matches(in: head, range: NSRange(location: 0, length: nsHead.length))

        for match in matches {
            let tag = nsHead.substring(with: match.range)
            guard let rel = attributeValue(in: tag, name: "rel")?.lowercased(),
                  rel.contains("icon"),
                  !rel.contains("mask-icon"),
                  !rel.contains("apple-touch-icon"),
                  let href = attributeValue(in: tag, name: "href"),
                  !href.isEmpty,
                  let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL else {
                continue
            }

            let type = attributeValue(in: tag, name: "type")?.lowercased() ?? ""
            let media = attributeValue(in: tag, name: "media")?.lowercased() ?? ""
            let lowerHref = resolved.absoluteString.lowercased()

            var score = 10
            if type.contains("svg") || lowerHref.hasSuffix(".svg") {
                score += 40
            } else if type.contains("png") || lowerHref.hasSuffix(".png") {
                score += 25
            } else if lowerHref.hasSuffix(".ico") {
                score += 10
            }

            if media.contains("prefers-color-scheme: dark") || media.contains("prefers-color-scheme:dark") {
                score += isDarkBackground ? 60 : -50
            } else if media.contains("prefers-color-scheme: light") || media.contains("prefers-color-scheme:light") {
                score += isDarkBackground ? -30 : 60
            }

            if lowerHref.contains("dark") {
                score += isDarkBackground ? 20 : -20
            }

            candidates.append(Candidate(url: resolved, score: score))
        }

        // Preserve order by descending priority, deduplicated
        let sorted = candidates.sorted { $0.score > $1.score }
        var seen = Set<URL>()
        return sorted.compactMap { item in
            seen.insert(item.url).inserted ? item.url : nil
        }
    }

    private static func attributeValue(in tag: String, name: String) -> String? {
        let pattern = #"(?:^|\s)"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsTag = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: nsTag.length)) else {
            return nil
        }
        for group in 1...3 {
            let range = match.range(at: group)
            if range.location != NSNotFound {
                return nsTag.substring(with: range)
            }
        }
        return nil
    }

    private static func tintPreservingAlpha(_ image: NSImage, color: NSColor) -> NSImage? {
        let dim = 64
        var rect = CGRect(x: 0, y: 0, width: dim, height: dim)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let fullRect = CGRect(x: 0, y: 0, width: dim, height: dim)
        ctx.interpolationQuality = .high
        ctx.clear(fullRect)
        ctx.clip(to: fullRect, mask: cgImage)
        ctx.setFillColor(color.cgColor)
        ctx.fill(fullRect)

        guard let outCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: dim, height: dim))
    }

    private static func renderToRGBA(image: NSImage, width: Int, height: Int) -> [UInt8]? {
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        for i in 0..<(width * height) {
            let idx = i * 4
            let a = Int(buffer[idx + 3])
            if a > 0 && a < 255 {
                buffer[idx] = UInt8(min(255, (Int(buffer[idx]) * 255) / a))
                buffer[idx + 1] = UInt8(min(255, (Int(buffer[idx + 1]) * 255) / a))
                buffer[idx + 2] = UInt8(min(255, (Int(buffer[idx + 2]) * 255) / a))
            }
        }
        return buffer
    }
}

@MainActor
public final class FaviconCache {
    public static let shared = FaviconCache()

    private static let persistenceQueue = DispatchQueue(
        label: "dev.arch.favicon.persistence",
        qos: .utility
    )

    private struct CacheKey: Hashable {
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

    private func diskFileURL(forCacheIdentifier identifier: String) -> URL {
        let digest = SHA256.hash(data: Data(identifier.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return imagesDirectory.appendingPathComponent("\(hex).png")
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

    private func saveDiskImage(_ image: NSImage, for key: CacheKey) {
        guard let pngData = Self.encodePNG(image) else { return }
        let dir = imagesDirectory
        let fileURL = diskFileURL(forCacheIdentifier: diskIdentifier(for: key))
        Self.persistenceQueue.async {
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

    private static func encodePNG(_ image: NSImage) -> Data? {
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
        if let cached = cachedImage(forHost: host, iconURL: iconURL, isDarkBackground: isDarkBackground) {
            return cached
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
            if let extracted = FaviconImageProcessor.dominantAccentColor(from: result, isDarkBackground: isDarkBackground) {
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
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }
        let finalBase = http.url ?? pageURL
        guard Self.shouldAcceptHTMLIconDiscovery(requestedURL: pageURL, finalURL: finalBase) else {
            return []
        }
        // Only inspect first 64KB of HTML to keep parsing fast
        let slice = data.prefix(65536)
        let html = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? ""
        return FaviconImageProcessor.extractIconURLs(fromHTML: html, baseURL: finalBase, isDarkBackground: isDarkBackground)
    }

    private func fetchAndRenderIcon(url: URL, isDarkBackground: Bool) async -> NSImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue(MediaCompatibility.safariCompatibleUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
                return FaviconImageProcessor.adapt(rendered, isDarkBackground: isDarkBackground)
            }
            return nil
        }

        guard let image = NSImage(data: data), image.size.width > 1, image.size.height > 1 else {
            return nil
        }
        return FaviconImageProcessor.adapt(image, isDarkBackground: isDarkBackground)
    }
}

public extension Notification.Name {
    static let archFaviconDidUpdate = Notification.Name("dev.arch.faviconDidUpdate")
}

public struct FaviconView: View {
    public let host: String?
    public let iconURL: URL?
    public let fallbackText: String
    public let size: CGFloat
    public let isDarkBackground: Bool

    @State private var image: NSImage?
    @State private var refreshNonce: Int = 0

    public init(
        host: String?,
        iconURL: URL? = nil,
        fallbackText: String,
        size: CGFloat = 15,
        isDarkBackground: Bool = true
    ) {
        self.host = host
        self.iconURL = iconURL
        self.fallbackText = fallbackText
        self.size = size
        self.isDarkBackground = isDarkBackground
    }

    private struct LoadKey: Hashable {
        let host: String?
        let iconURL: URL?
        let isDark: Bool
        let nonce: Int
    }

    private var displayedImage: NSImage? {
        if let host, !host.isEmpty {
            if let cached = FaviconCache.shared.cachedImage(forHost: host, iconURL: iconURL, isDarkBackground: isDarkBackground) {
                return cached
            }
        } else if let iconURL {
            if let cached = FaviconCache.shared.cachedImage(forHost: "", iconURL: iconURL, isDarkBackground: isDarkBackground) {
                return cached
            }
        }
        return image
    }

    public var body: some View {
        Group {
            if let resolved = displayedImage {
                Image(nsImage: resolved)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Text(String(fallbackText.prefix(1)).uppercased())
                    .font(.system(size: max(9, size * 0.62), weight: .semibold, design: .rounded))
                    .frame(width: size, height: size)
                    .background(.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.26))
            }
        }
        .task(id: LoadKey(host: host, iconURL: iconURL, isDark: isDarkBackground, nonce: refreshNonce)) {
            let resolvedHost = host ?? ""
            guard !resolvedHost.isEmpty || iconURL != nil else {
                image = nil
                return
            }
            if let cached = FaviconCache.shared.cachedImage(forHost: resolvedHost, iconURL: iconURL, isDarkBackground: isDarkBackground) {
                image = cached
            } else {
                image = await FaviconCache.shared.loadImage(forHost: resolvedHost, iconURL: iconURL, isDarkBackground: isDarkBackground)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .archFaviconDidUpdate)) { notification in
            if let updatedHost = notification.object as? String,
               let currentHost = host?.lowercased(),
               updatedHost == currentHost {
                refreshNonce += 1
            }
        }
    }
}
