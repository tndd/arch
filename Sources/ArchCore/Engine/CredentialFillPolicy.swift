import Foundation

/// 保存した認証情報を入力してよいページの判定。
internal enum CredentialFillPolicy {
    /// 暗号化されていないページは、通信を細工した相手が成りすませる。この Mac 内で完結する接続先だけを例外にする。
    static func allows(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
        default: return false
        }
    }

    /// 入力までの間にページが移ることがあるため、ページ側でも同じ条件を確かめる。
    static let pageCheckJS = """
        const local = location.hostname === 'localhost' || location.hostname.endsWith('.localhost')
            || location.hostname === '127.0.0.1' || location.hostname === '[::1]';
        if (location.protocol !== 'https:' && !(location.protocol === 'http:' && local)) return;
    """
}
