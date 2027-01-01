import Foundation

public enum URLResolver {
    public static func resolve(_ rawInput: String, searchEngineTemplate: String = "https://www.google.com/search?q=%@") -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Explicit scheme (http, https, file, about, etc.)
        if let range = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<range.lowerBound]).lowercased()
            if ["http", "https", "file", "about"].contains(scheme) {
                if let url = URL(string: trimmed) {
                    return url
                }
                if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                    return URL(string: encoded)
                }
            }
        }

        if trimmed.lowercased() == "about:blank" { return URL(string: "about:blank") }

        // Localhost or IP or domain-like input without whitespace
        if !trimmed.contains(where: { $0.isWhitespace }) {
            let lower = trimmed.lowercased()
            let looksLikeLocalhost = lower == "localhost"
                || lower.hasPrefix("localhost:")
                || lower.hasPrefix("localhost/")
                || lower.hasPrefix("127.0.0.1")
                || lower.hasPrefix("0.0.0.0")
                || lower.hasPrefix("[::1]")

            if looksLikeLocalhost {
                return URL(string: "http://\(trimmed)")
            }

            // Domain check: contains a dot, not starting/ending with dot, plausible TLD or port
            let hostPart = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
            let hostWithoutPort = hostPart.split(separator: ":").first.map(String.init) ?? hostPart
            let labels = hostWithoutPort.split(separator: ".")
            if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
                // `3.14` のような数値は検索する。LAN 内の機器は https を持たないことが多いので http で開く。
                guard let octets = ipv4Octets(hostWithoutPort) else { return searchURL(trimmed, searchEngineTemplate) }
                return URL(string: "\(isPrivateIPv4(octets) ? "http" : "https")://\(trimmed)")
            }
            if hostPart.contains("@") || (trimmed == hostWithoutPort && labels.last.map(isSourceFileExtension) == true) {
                return searchURL(trimmed, searchEngineTemplate)
            }
            if labels.count >= 2, labels.last?.lowercased() == "local" {
                return URL(string: "http://\(trimmed)")
            }
            if labels.count >= 2,
               !hostWithoutPort.hasPrefix("."),
               !hostWithoutPort.hasSuffix("."),
               let lastLabel = labels.last,
               lastLabel.count >= 2,
               lastLabel.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return URL(string: "https://\(trimmed)")
            }
        }

        return searchURL(trimmed, searchEngineTemplate)
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0.map { (0...255).contains($0) } == true }) else { return nil }
        return parts.compactMap { $0 }
    }

    private static func isPrivateIPv4(_ octets: [Int]) -> Bool {
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }

    /// トップレベルドメインに存在せず、ファイル名やライブラリ名として検索されることが多い末尾。
    private static func isSourceFileExtension(_ label: Substring) -> Bool {
        [
            "js", "ts", "jsx", "tsx", "mjs", "cjs", "json", "swift", "java", "kt", "cpp", "hpp", "css", "scss",
            "html", "htm", "xml", "yml", "yaml", "toml", "txt", "csv", "log", "pdf", "png", "jpg", "jpeg", "gif", "svg",
            "exe", "dmg", "pkg", "plist", "vue", "php", "rb", "lua", "sql", "ini", "conf"
        ].contains(label.lowercased())
    }

    private static func searchURL(_ trimmed: String, _ searchEngineTemplate: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let query = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        let formatted = searchEngineTemplate.replacingOccurrences(of: "%@", with: query)
        return URL(string: formatted)
    }

    public static func normalizeHost(_ rawHost: String?) -> String? {
        guard let raw = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("www.") {
            let stripped = String(raw.dropFirst(4))
            return stripped.isEmpty ? nil : stripped
        }
        return raw
    }

    public static func host(for url: URL?) -> String? {
        normalizeHost(url?.host)
    }
}
