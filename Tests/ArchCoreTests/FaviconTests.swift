import AppKit
import Foundation
import Testing
@testable import ArchCore

// 旧 ArchCheck §7 / §19(前半) / §23(前半) からの移行。
// 対応表:
//   "Favicon HTML extractor prioritizes dark SVG icon"                       -> htmlExtractorPrioritizesDarkSVG()
//   "FaviconImageProcessor cleanly tints transparent dark monochrome icon to white" -> tintsMonochromeIconToWhite()
//   "FaviconImageProcessor extracts dominant accent color for colorful icons and returns nil for monochrome" -> dominantAccentColor()
//   "FaviconCache rejects HTML icon discovery after cross-host auth redirects (e.g. mail.google.com -> accounts.google.com)" -> rejectsCrossHostAuthRedirects()
//   "FaviconCache persists live icon URLs to disk across app restarts"       -> persistsLiveIconURLsAcrossRestarts()
//   "BrowserTab persists faviconURLString in state.json across app restarts" -> tabPersistsFaviconURLString()
@Suite("Favicon", .serialized)
struct FaviconTests {
    @Test("Favicon HTML extractor prioritizes dark SVG icon")
    func htmlExtractorPrioritizesDarkSVG() {
        let sampleHTML = """
        <html><head>
          <link rel="icon" type="image/png" href="/legacy.png">
          <link rel="icon" type="image/svg+xml" media="(prefers-color-scheme: light)" href="/favicon-light.svg">
          <link rel="icon" type="image/svg+xml" media="(prefers-color-scheme: dark)" href="/favicon-dark.svg">
        </head></html>
        """
        let darkCandidates = FaviconImageProcessor.extractIconURLs(
            fromHTML: sampleHTML,
            baseURL: URL(string: "https://github.com")!,
            isDarkBackground: true
        )
        #expect(darkCandidates.first?.absoluteString == "https://github.com/favicon-dark.svg")
    }

    @Test("FaviconImageProcessor cleanly tints transparent dark monochrome icon to white")
    func tintsMonochromeIconToWhite() {
        // Transparent canvas with dark monochrome circle (like GitHub's favicon.svg)
        let size = NSSize(width: 64, height: 64)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.clear.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor(srgbRed: 0.14, green: 0.16, blue: 0.18, alpha: 1.0).setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
        img.unlockFocus()

        let adapted = FaviconImageProcessor.adapt(img, isDarkBackground: true)
        var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        guard let cg = adapted.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let data = cg.dataProvider?.data as Data? else {
            Issue.record("Failed to obtain CGImage data from adapted favicon")
            return
        }
        let bytesPerRow = cg.bytesPerRow
        let cornerAlpha = data[3]
        let centerOffset = 32 * bytesPerRow + 32 * 4
        let centerR = data[centerOffset]
        let centerA = data[centerOffset + 3]
        #expect(cornerAlpha < 10 && centerR > 230 && centerA > 230)
    }

    @MainActor
    @Test("FaviconImageProcessor extracts dominant accent color for colorful icons and returns nil for monochrome")
    func dominantAccentColor() {
        // Build a 32x32 red tile (YouTube-like) and a 32x32 monochrome dark glyph
        func makeTestImage(color: NSColor) -> NSImage {
            let img = NSImage(size: NSSize(width: 32, height: 32))
            img.lockFocus()
            NSColor.clear.setFill()
            NSRect(x: 0, y: 0, width: 32, height: 32).fill()
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 6, y: 8, width: 20, height: 16), xRadius: 4, yRadius: 4).fill()
            img.unlockFocus()
            return img
        }
        let redAccent = FaviconImageProcessor.dominantAccentColor(
            from: makeTestImage(color: NSColor(srgbRed: 1.0, green: 0.05, blue: 0.05, alpha: 1.0)),
            isDarkBackground: true
        )
        let monoAccent = FaviconImageProcessor.dominantAccentColor(
            from: makeTestImage(color: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)),
            isDarkBackground: true
        )
        #expect((redAccent != nil) && (monoAccent == nil))
    }

    @MainActor
    @Test("FaviconCache rejects HTML icon discovery after cross-host auth redirects (e.g. mail.google.com -> accounts.google.com)")
    func rejectsCrossHostAuthRedirects() {
        let rejectAuthRedirect = !FaviconCache.shouldAcceptHTMLIconDiscovery(
            requestedURL: URL(string: "https://mail.google.com/")!,
            finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier")!
        )
        let rejectGmailRootRedirect = !FaviconCache.shouldAcceptHTMLIconDiscovery(
            requestedURL: URL(string: "https://gmail.com/")!,
            finalURL: URL(string: "https://accounts.google.com/ServiceLogin")!
        )
        let allowWWWRedirect = FaviconCache.shouldAcceptHTMLIconDiscovery(
            requestedURL: URL(string: "https://github.com/")!,
            finalURL: URL(string: "https://www.github.com/explore")!
        )
        #expect(rejectAuthRedirect && rejectGmailRootRedirect && allowWWWRedirect)
    }

    @MainActor
    @Test("FaviconCache persists live icon URLs to disk across app restarts")
    func persistsLiveIconURLsAcrossRestarts() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-favicon-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let gmailIconURL = URL(string: "https://ssl.gstatic.com/ui/v1/icons/mail/images/favicon_gmail_2026_v2.ico")!
        let cache1 = FaviconCache(cacheDirectory: tempDir.appendingPathComponent("favicons", isDirectory: true))
        cache1.registerLiveIconURL(gmailIconURL, forHost: "mail.google.com")
        cache1.flushPersistence()

        // Simulate app restart with a fresh FaviconCache pointing at the same directory
        let cache2 = FaviconCache(cacheDirectory: tempDir.appendingPathComponent("favicons", isDirectory: true))
        #expect(cache2.liveIconURL(forHost: "mail.google.com") == gmailIconURL)
    }

    @MainActor
    @Test("テスト実行中の共有キャッシュは一時ディレクトリを使う")
    func sharedCacheStaysOutOfUserData() {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        #expect(FaviconCache.shared.cacheDirectory.standardizedFileURL.path.hasPrefix(temporary))
    }

    @MainActor
    @Test("BrowserTab persists faviconURLString in state.json across app restarts")
    func tabPersistsFaviconURLString() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-favicon-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let gmailIconURL = URL(string: "https://ssl.gstatic.com/ui/v1/icons/mail/images/favicon_gmail_2026_v2.ico")!
        let stateURL = tempDir.appendingPathComponent("state.json")
        let store1 = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let gmailTab = BrowserTab(
            title: "Inbox - Gmail",
            urlString: "https://mail.google.com/mail/u/0/#inbox",
            pinnedURLString: "https://gmail.com",
            faviconURLString: gmailIconURL.absoluteString,
            isFavorite: true
        )
        store1.spaces[store1.activeSpaceIndex].tabs.append(gmailTab)
        store1.saveImmediately()

        let store2 = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let restoredTab = store2.tab(withID: gmailTab.id)
        #expect((restoredTab?.faviconURL == gmailIconURL) && (restoredTab?.pinnedURLString == "https://gmail.com"))
    }

    @Test("FaviconImageProcessor inverts opaque low-contrast dark icon on dark background and preserves dark-on-light")
    func adaptsOpaqueDarkAndTransparentLightMonochromeIcons() {
        // 1. Opaque near-black icon (no transparent corners, dark foreground on black) -> inverted on dark bg
        let size = NSSize(width: 64, height: 64)
        let opaqueDark = NSImage(size: size)
        opaqueDark.lockFocus()
        NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1.0).setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
        opaqueDark.unlockFocus()

        let adaptedDark = FaviconImageProcessor.adapt(opaqueDark, isDarkBackground: true)
        let darkProfile = FaviconImageProcessor.analyze(adaptedDark)
        #expect((darkProfile?.averageLuminance ?? 0) > 180)

        // Same opaque dark icon on light background remains dark (already high contrast)
        let adaptedOnLight = FaviconImageProcessor.adapt(opaqueDark, isDarkBackground: false)
        let lightBgProfile = FaviconImageProcessor.analyze(adaptedOnLight)
        #expect((lightBgProfile?.averageLuminance ?? 255) < 80)

        // 2. Transparent white logo on light background -> tinted dark
        let whiteGlyph = NSImage(size: size)
        whiteGlyph.lockFocus()
        NSColor.clear.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
        whiteGlyph.unlockFocus()

        let adaptedWhiteOnLight = FaviconImageProcessor.adapt(whiteGlyph, isDarkBackground: false)
        let whiteOnLightProfile = FaviconImageProcessor.analyze(adaptedWhiteOnLight)
        #expect((whiteOnLightProfile?.averageLuminance ?? 255) < 60)

        // 3. Opaque black tile with bright white emblem (like X icon) should NOT be inverted on dark bg
        let xStyleIcon = NSImage(size: size)
        xStyleIcon.lockFocus()
        NSColor.black.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 18, y: 18, width: 28, height: 28)).fill()
        xStyleIcon.unlockFocus()

        let adaptedX = FaviconImageProcessor.adapt(xStyleIcon, isDarkBackground: true)
        let xProfile = FaviconImageProcessor.analyze(adaptedX)
        #expect((xProfile?.edgeLuminance ?? 255) < 30)
    }

    @Test("Space uses macOS standard 7-color palette with gray default and adapts backgrounds to Dark/Light Mode (#159)")
    func spaceLightModeAdaptation() throws {
        // デフォルト色はグレー
        let defaultSpace = Space(name: "Personal")
        #expect(defaultSpace.themeColor == .gray)
        #expect(defaultSpace.isAchromaticDarkTheme)
        #expect(defaultSpace.effectiveIsDark(isSystemDarkMode: true) == true)
        #expect(defaultSpace.effectiveIsDark(isSystemDarkMode: false) == false)
        #expect(defaultSpace.effectivePrimaryColor(isSystemDarkMode: false) == SpaceThemeColor.gray.lightPrimary)

        // 有彩色（ブルー・レッド等）も Dark/Light 両方で macOS 標準テーマ背景に適応する
        let blueSpace = Space(name: "Work", themeColor: .blue)
        #expect(!blueSpace.isAchromaticDarkTheme)
        #expect(blueSpace.effectiveIsDark(isSystemDarkMode: true) == true)
        #expect(blueSpace.effectiveIsDark(isSystemDarkMode: false) == false)
        #expect(blueSpace.effectivePrimaryColor(isSystemDarkMode: true) == SpaceThemeColor.blue.darkPrimary)
        #expect(blueSpace.effectivePrimaryColor(isSystemDarkMode: false) == SpaceThemeColor.blue.lightPrimary)

        let redSpace = Space(name: "Creative", themeColor: .red)
        #expect(redSpace.effectivePrimaryColor(isSystemDarkMode: true) == SpaceThemeColor.red.darkPrimary)
        #expect(redSpace.effectivePrimaryColor(isSystemDarkMode: false) == SpaceThemeColor.red.lightPrimary)

        // 旧 state.json（iconName + 旧 RGB primary/secondary のみ）からの後方互換デコード
        let legacyJSON = """
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "name": "Legacy Forest",
          "iconName": "leaf.fill",
          "primaryColor": {"red": 0.11, "green": 0.24, "blue": 0.21, "alpha": 1.0},
          "secondaryColor": {"red": 0.17, "green": 0.33, "blue": 0.26, "alpha": 1.0}
        }
        """
        let decoded = try JSONDecoder().decode(Space.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "Legacy Forest")
        #expect(decoded.themeColor == .green)
    }

    @MainActor
    @Test("ルート要素を :root で塗る SVG（chatgpt.com の favicon.svg と同じ形）が白紙にならない（#207）", arguments: [false, true])
    func rendersRootStyledSVG(isDark: Bool) async throws {
        // 塗りは `<style>` の `:root` だけが与え、属性は `fill="none"`。HTML に直接埋め込むと `:root` が
        // `<html>` を指すため、何も描かれなくなる。
        let svg = """
        <!-- favicon -->
        <svg xmlns="http://www.w3.org/2000/svg" width="180" height="180" viewBox="0 0 180 180" fill="none">
          <style>:root { fill: #000; } @media (prefers-color-scheme: dark) { :root { fill: #fff; } }</style>
          <rect x="45" y="45" width="90" height="90"/>
        </svg>
        """
        let image = try #require(await OffscreenSVGRenderer.shared.render(svgData: Data(svg.utf8), isDarkBackground: isDark))
        let center = try #require(Self.centerColor(of: image))
        #expect(center.alphaComponent > 0.9)
        #expect(isDark ? center.redComponent > 0.9 : center.redComponent < 0.1)
    }

    @MainActor
    @Test("名前空間と viewBox を省いた SVG も枠いっぱいに描く")
    func rendersSVGWithoutNamespaceOrViewBox() async throws {
        let svg = ##"<svg width="16" height="16"><rect width="16" height="16" fill="#f00"/></svg>"##
        let image = try #require(await OffscreenSVGRenderer.shared.render(svgData: Data(svg.utf8), isDarkBackground: true))
        var rect = CGRect(origin: .zero, size: image.size)
        let rep = NSBitmapImageRep(cgImage: try #require(image.cgImage(forProposedRect: &rect, context: nil, hints: nil)))
        // 64pt の枠の中央 56pt を塗り、外周の 4pt は空く。
        let edge = rep.pixelsWide / 8
        #expect((rep.colorAt(x: edge, y: edge)?.alphaComponent ?? 0) > 0.9)
        #expect((rep.colorAt(x: 1, y: 1)?.alphaComponent ?? 1) < 0.1)
    }

    @Test("透過付きインデックスカラーの ICO を、PNG に保存しても崩れない形にする")
    func keepsIndexedIconIntact() throws {
        // 2×2 のパレット画像（左の列が赤、右の列が青）。透過情報を持つと 1 画素が「番号＋透過」の 16bit になる。
        let table: [UInt8] = [255, 0, 0, 0, 0, 255]
        let space = try #require(CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 1, colorTable: table))
        let pixels: [UInt8] = [0, 255, 1, 255, 0, 255, 1, 255]
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let indexed = try #require(CGImage(
            width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let adapted = FaviconImageProcessor.adapt(NSImage(cgImage: indexed, size: NSSize(width: 2, height: 2)), isDarkBackground: true)
        let tiff = try #require(adapted.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let saved = try #require(NSBitmapImageRep(data: png))
        let left = try #require(saved.colorAt(x: 0, y: 1)?.usingColorSpace(.sRGB))
        let right = try #require(saved.colorAt(x: saved.pixelsWide - 1, y: 1)?.usingColorSpace(.sRGB))
        #expect(left.redComponent > 0.9 && left.blueComponent < 0.1)
        #expect(right.blueComponent > 0.9 && right.redComponent < 0.1)
    }

    @Test("角の透明な白いタイルに黒い絵柄があるアイコンは、塗りつぶさない", arguments: [false, true])
    func keepsRoundedTileDetail(isDark: Bool) throws {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.white.cgColor)
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerWidth: 12, cornerHeight: 12, transform: nil))
        context.fillPath()
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 20, y: 20, width: 24, height: 24))
        let tile = NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: 64, height: 64))

        let adapted = FaviconImageProcessor.adapt(tile, isDarkBackground: isDark)

        #expect(try #require(Self.centerColor(of: adapted)).redComponent < 0.1)
    }

    private static func centerColor(of image: NSImage) -> NSColor? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
    }
}
