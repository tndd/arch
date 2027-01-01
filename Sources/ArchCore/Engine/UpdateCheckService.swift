import Foundation

public struct AppReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let htmlURL: URL
    public let dmgDownloadURL: URL?
    public let releaseNotes: String

    public init(
        version: String,
        tagName: String,
        htmlURL: URL,
        dmgDownloadURL: URL? = nil,
        releaseNotes: String = ""
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.dmgDownloadURL = dmgDownloadURL
        self.releaseNotes = releaseNotes
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case updateAvailable(AppReleaseInfo)
    case upToDate(currentVersion: String)
    case failed(String)
}

/// Lightweight HTTPS-only GitHub Releases update checker (#86).
public enum UpdateCheckService {
    public static let defaultRepo = "tndd/arch"
    public static let fallbackAppVersion = "0.4.0"

    public static var currentAppVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return fallbackAppVersion
    }

    public static func latestReleaseAPIURL(repo: String = defaultRepo) -> URL? {
        URL(string: "https://api.github.com/repos/\(repo)/releases/latest")
    }

    /// Compares semantic version strings (ignoring leading `v`/`V` and pre-release metadata).
    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let lhs = parseVersionComponents(candidate)
        let rhs = parseVersionComponents(current)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let a = i < lhs.count ? lhs[i] : 0
            let b = i < rhs.count ? rhs[i] : 0
            if a != b {
                return a > b
            }
        }
        return false
    }

    internal static func parseVersionComponents(_ raw: String) -> [Int] {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed = String(trimmed.dropFirst())
        }
        if let dashIdx = trimmed.firstIndex(of: "-") {
            trimmed = String(trimmed[..<dashIdx])
        }
        if let plusIdx = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIdx])
        }
        return trimmed
            .split(separator: ".")
            .compactMap { Int($0) }
    }

    /// Parses GitHub's `/releases/latest` JSON payload and compares it against `currentVersion`.
    public static func parseLatestRelease(
        from data: Data,
        currentVersion: String
    ) -> UpdateCheckResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = root["tag_name"] as? String,
              let htmlURLString = root["html_url"] as? String,
              let htmlURL = URL(string: htmlURLString) else {
            return .failed(L10n.tr("リリース情報の解析に失敗しました"))
        }

        let isDraft = (root["draft"] as? Bool) ?? false
        let isPrerelease = (root["prerelease"] as? Bool) ?? false
        if isDraft || isPrerelease {
            return .upToDate(currentVersion: currentVersion)
        }

        let normalizedVersion = tagName.hasPrefix("v") || tagName.hasPrefix("V")
            ? String(tagName.dropFirst())
            : tagName

        var dmgURL: URL?
        if let assets = root["assets"] as? [[String: Any]] {
            for asset in assets {
                if let name = asset["name"] as? String,
                   name.lowercased().hasSuffix(".dmg"),
                   let dl = asset["browser_download_url"] as? String,
                   let url = URL(string: dl) {
                    dmgURL = url
                    break
                }
            }
        }

        if isNewerVersion(normalizedVersion, than: currentVersion) {
            let notes = (root["body"] as? String) ?? ""
            return .updateAvailable(AppReleaseInfo(
                version: normalizedVersion,
                tagName: tagName,
                htmlURL: htmlURL,
                dmgDownloadURL: dmgURL,
                releaseNotes: notes
            ))
        }
        return .upToDate(currentVersion: currentVersion)
    }

    public static func checkForUpdates(
        currentVersion: String = currentAppVersion,
        repo: String = defaultRepo,
        session: URLSession = .archIsolated
    ) async -> UpdateCheckResult {
        guard let url = latestReleaseAPIURL(repo: repo) else {
            return .failed(L10n.tr("無効なリポジトリURLです"))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8.0
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Arch/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed(L10n.tr("サーバー応答が無効です"))
            }
            if http.statusCode == 404 {
                return .upToDate(currentVersion: currentVersion)
            }
            guard (200...299).contains(http.statusCode) else {
                return .failed("HTTP \(http.statusCode)")
            }
            return parseLatestRelease(from: data, currentVersion: currentVersion)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
