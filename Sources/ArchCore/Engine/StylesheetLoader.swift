import Foundation
@preconcurrency import WebKit

/// ページから中身を読めない別ドメインの CSS を、色の変換用に取り寄せる。
/// 呼び出せるのは隔離された `.defaultClient` のスクリプトだけで、Cookie は送らない。
@MainActor
final class StylesheetLoader: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = StylesheetLoader()
    nonisolated private static let maximumBytes = 4 * 1024 * 1024

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let text = message.body as? String,
              let url = URL(string: text),
              let page = [message.frameInfo.request.url, message.webView?.url].compactMap({ $0 }).first(where: { $0.host != nil }),
              Self.isAllowed(url, from: page) else {
            return (nil, "unsupported stylesheet URL")
        }
        var request = URLRequest(url: url)
        request.setValue("text/css,*/*;q=0.1", forHTTPHeaderField: "Accept")
        if let scheme = page.scheme, let host = page.host {
            request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
        }
        if let agent = message.webView?.customUserAgent, !agent.isEmpty {
            request.setValue(agent, forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await session.data(for: request),
              let css = Self.decode(data, response: response) else {
            return (nil, "stylesheet could not be loaded")
        }
        return (css, nil)
    }

    /// ページと同じか、より安全な接続だけを許す。
    nonisolated static func isAllowed(_ url: URL, from page: URL) -> Bool {
        switch (url.scheme?.lowercased(), page.scheme?.lowercased()) {
        case ("https", "https"), ("https", "http"), ("http", "http"): return url.host != nil
        default: return false
        }
    }

    nonisolated static func decode(_ data: Data, response: URLResponse) -> String? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.lowercased() == "text/css", data.count <= maximumBytes else { return nil }
        if let name = http.textEncodingName {
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return text
            }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
