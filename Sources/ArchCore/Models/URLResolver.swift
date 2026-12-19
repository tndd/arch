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
            if labels.count >= 2,
               !hostWithoutPort.hasPrefix("."),
               !hostWithoutPort.hasSuffix("."),
               let lastLabel = labels.last,
               lastLabel.count >= 2,
               lastLabel.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return URL(string: "https://\(trimmed)")
            }
        }

        // Fallback to web search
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
