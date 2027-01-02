import AppKit
import CoreGraphics
import Foundation
import SwiftUI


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

    /// 目に見える画素が 1 つもない画像かどうか。
    static func isBlank(_ image: NSImage) -> Bool {
        guard let rgba = renderToRGBA(image: image, width: 64, height: 64) else { return true }
        return !stride(from: 3, to: rgba.count, by: 4).contains { rgba[$0] >= 25 }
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
    public static func adapt(_ original: NSImage, isDarkBackground: Bool) -> NSImage {
        let image = normalized(original) ?? original
        guard let profile = analyze(image) else { return image }
        guard profile.isMonochrome else { return image }

        let hasTransparentBackdrop = profile.hasTransparentEdges || profile.transparentPixelRatio >= 0.12

        if hasTransparentBackdrop {
            // 塗り替えるのは単色のロゴだけ。角丸のタイルも角が透明なので、中に反対の明るさの絵柄があるものは残す。
            // Transparent dark glyph on dark background -> crisp off-white preserving alpha
            if isDarkBackground && profile.averageLuminance < 100 && profile.brightPixelRatio < 0.08 {
                return tintPreservingAlpha(image, color: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)) ?? image
            }
            // Transparent light/white glyph on light background -> crisp dark ink preserving alpha
            if !isDarkBackground && profile.averageLuminance > 180 && profile.darkPixelRatio < 0.08 {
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

    /// 一番大きい解像度を、普通の RGBA の画像にする。ICO にある透過付きのインデックスカラーは、
    /// そのままだと PNG への変換が縦縞になり、切り抜きの型にも使えない。
    private static func normalized(_ image: NSImage) -> NSImage? {
        let width = image.representations.map(\.pixelsWide).max() ?? 0
        let height = image.representations.map(\.pixelsHigh).max() ?? 0
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard width > 0, height > 0,
              let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { NSImage(cgImage: $0, size: image.size) }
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

