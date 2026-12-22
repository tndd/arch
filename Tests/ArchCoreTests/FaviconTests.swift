import AppKit
import Foundation
import Testing
import ArchCore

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
        let restoredTab = store2.spaces.flatMap(\.tabs).first(where: { $0.id == gmailTab.id })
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

    @Test("Space effective colors switch only achromatic dark spaces to light theme in Light Mode")
    func spaceLightModeAdaptation() {
        let graphite = Space(
            name: "Personal",
            primaryColor: RGBAColor.presets[0].primary,
            secondaryColor: RGBAColor.presets[0].secondary
        )
        #expect(graphite.isAchromaticDarkTheme)
        #expect(graphite.effectiveIsDark(isSystemDarkMode: true) == true)
        #expect(graphite.effectiveIsDark(isSystemDarkMode: false) == false)
        #expect(graphite.effectivePrimaryColor(isSystemDarkMode: false) == RGBAColor.lightModeNeutralPrimary)

        let indigo = Space(
            name: "Work",
            primaryColor: RGBAColor.presets[1].primary,
            secondaryColor: RGBAColor.presets[1].secondary
        )
        #expect(!indigo.isAchromaticDarkTheme)
        #expect(indigo.effectiveIsDark(isSystemDarkMode: false) == true)
        #expect(indigo.effectivePrimaryColor(isSystemDarkMode: false) == indigo.primaryColor)

        let coral = Space(
            name: "Creative",
            primaryColor: RGBAColor.presets[3].primary,
            secondaryColor: RGBAColor.presets[3].secondary
        )
        #expect(!coral.isAchromaticDarkTheme)
        #expect(coral.effectivePrimaryColor(isSystemDarkMode: false) == coral.primaryColor)
    }
}
