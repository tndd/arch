import Foundation

extension URLSession {
    /// アプリ自身の補助通信（アイコン・検索候補・更新確認）用。
    /// 共有セッションは Cookie をスペース横断で溜めるため、保存も送信もしないものを使う。
    public static let archIsolated: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()
}
