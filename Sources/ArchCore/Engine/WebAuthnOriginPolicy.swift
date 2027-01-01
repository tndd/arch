import Darwin
import Foundation
@preconcurrency import WebKit

/// パスキー依頼の接続元を検証する。ページのスクリプトが申告した `origin` は偽装できるため使わず、
/// WebKit が持つフレームの接続元だけを根拠にする。
internal enum WebAuthnOriginPolicy {
    /// 署名に使ってよい接続元。`https` か、開発用の `localhost` だけを許す。
    static func origin(scheme: String, host: String, port: Int) -> String? {
        let scheme = scheme.lowercased()
        let host = host.lowercased()
        guard !host.isEmpty else { return nil }
        let isLocal = host == "localhost" || host.hasSuffix(".localhost")
        guard scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        return port == 0 || port == defaultPort ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
    }

    @MainActor
    static func origin(of frame: WKFrameInfo) -> String? {
        let source = frame.securityOrigin
        return origin(scheme: source.protocol, host: source.host, port: source.port)
    }

    static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme, let host = url.host else { return nil }
        return origin(scheme: scheme, host: host, port: url.port ?? 0)
    }

    /// `rpId` は接続元のホストそのものか、その登録可能な親ドメインでなければならない。
    static func isAllowed(rpId rawRPID: String, forOrigin origin: String) -> Bool {
        let rpId = rawRPID.lowercased()
        guard let host = URL(string: origin)?.host?.lowercased(), !rpId.isEmpty else { return false }
        if host == rpId { return true }
        guard host.hasSuffix("." + rpId), rpId.contains("."), !isIPAddress(host) else { return false }
        return !isPublicSuffix(rpId)
    }

    private static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator: ".").allSatisfy { Int($0) != nil }
    }

    /// `co.jp` のように誰でも取得できる階層。OS の一覧を引けないときは、2 階層のドメインを認めない側に倒す。
    private static func isPublicSuffix(_ domain: String) -> Bool {
        typealias Lookup = @convention(c) (CFString) -> Bool
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CFHostIsDomainTopLevel") else {
            return domain.split(separator: ".").count <= 2
        }
        return unsafeBitCast(symbol, to: Lookup.self)(domain as CFString)
    }
}
