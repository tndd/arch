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
}
