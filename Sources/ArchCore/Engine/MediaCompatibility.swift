import AppKit
import Foundation

public struct DRMServiceMatch: Equatable, Sendable {
    public let domain: String
    public let serviceName: String
}

public enum MediaCompatibility {
    /// Streaming platforms known to require Widevine CDM or Safari-entitled FairPlay DRM.
    private static let knownDRMServices: [(domain: String, name: String)] = [
        ("netflix.com", "Netflix"),
        ("primevideo.com", "Prime Video"),
        ("amazon.co.jp", "Amazon Prime Video"),
        ("disneyplus.com", "Disney+"),
        ("hulu.jp", "Hulu"),
        ("hulu.com", "Hulu"),
        ("video.unext.jp", "U-NEXT"),
        ("dazn.com", "DAZN"),
        ("abema.tv", "ABEMA"),
        ("tver.jp", "TVer"),
        ("tv.apple.com", "Apple TV+"),
        ("max.com", "Max"),
        ("open.spotify.com", "Spotify Web Player"),
        ("music.apple.com", "Apple Music"),
        ("crunchyroll.com", "Crunchyroll"),
        ("fod.fujitv.co.jp", "FOD"),
        ("lemino.docomo.ne.jp", "Lemino")
    ]

    public static func detectDRMService(for url: URL?) -> DRMServiceMatch? {
        guard let url, let host = URLResolver.host(for: url) else { return nil }
        let path = url.path.lowercased()

        // Avoid false positive on normal Amazon shopping pages; only flag Prime Video paths
        if host == "amazon.co.jp" || host == "amazon.com" {
            let isPrimeVideoPath = path.contains("/gp/video")
                || path.contains("/primevideo")
                || path.contains("/detail/") && path.contains("video")
            if isPrimeVideoPath {
                return DRMServiceMatch(domain: host, serviceName: "Amazon Prime Video")
            }
            return nil
        }

        for entry in knownDRMServices where entry.domain != "amazon.co.jp" {
            if host == entry.domain || host.hasSuffix("." + entry.domain) {
                return DRMServiceMatch(domain: entry.domain, serviceName: entry.name)
            }
        }
        return nil
    }

    /// Matches the local macOS Safari version dynamically so sites like YouTube see an authentic
    /// Safari User-Agent rather than an outdated hardcoded version string.
    public static let safariVersionString: String = {
        let plistURL = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
        if let data = try? Data(contentsOf: plistURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let shortVer = dict["CFBundleShortVersionString"] as? String,
           !shortVer.isEmpty {
            return shortVer
        }
        return "18.3"
    }()

    public static var safariCompatibleUserAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersionString) Safari/605.1.15"
    }

    @MainActor
    public static func openInSafari(_ url: URL) -> Bool {
        open(url, bundleIdentifiers: ["com.apple.Safari"])
    }

    @MainActor
    public static func openInChromiumOrFallback(_ url: URL) -> Bool {
        let chromiumCandidates = [
            "com.google.Chrome",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "company.thebrowser.Browser",
            "com.apple.Safari"
        ]
        return open(url, bundleIdentifiers: chromiumCandidates)
    }

    @MainActor
    private static var cachedChromeName: String??

    @MainActor
    public static func installedChromeName() -> String? {
        if let cached = cachedChromeName {
            return cached
        }
        let candidates: [(id: String, label: String)] = [
            ("com.google.Chrome", "Chrome"),
            ("com.brave.Browser", "Brave"),
            ("com.microsoft.edgemac", "Edge")
        ]
        for candidate in candidates {
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate.id) != nil {
                cachedChromeName = .some(candidate.label)
                return candidate.label
            }
        }
        cachedChromeName = .some(nil)
        return nil
    }

    @MainActor
    private static func open(_ url: URL, bundleIdentifiers: [String]) -> Bool {
        for bundleID in bundleIdentifiers {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                return true
            }
        }
        return NSWorkspace.shared.open(url)
    }
}
