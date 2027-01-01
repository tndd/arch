import Foundation

public struct TabLoadError: Equatable, Sendable {
    public let url: URL?
    public let domain: String
    public let code: Int
    public let title: String
    public let message: String
    public let technicalDetail: String
    public let iconName: String

    public init(
        url: URL?,
        domain: String,
        code: Int,
        title: String,
        message: String,
        technicalDetail: String,
        iconName: String
    ) {
        self.url = url
        self.domain = domain
        self.code = code
        self.title = title
        self.message = message
        self.technicalDetail = technicalDetail
        self.iconName = iconName
    }

    /// Converts a WebKit navigation error into a user-facing `TabLoadError`.
    /// Returns `nil` for cancelled navigations (`NSURLErrorCancelled`) and WebKit policy-change
    /// interrupts (e.g. download handoffs, `WebKitErrorDomain` code 102).
    public static func from(_ error: Error, failingURL: URL?) -> TabLoadError? {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return nil
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return nil
        }

        let resolvedURL = failingURL
            ?? (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        let host = resolvedURL?.host ?? resolvedURL?.absoluteString ?? ""
        let detail = "\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"

        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("インターネットに接続されていません"),
                    message: L10n.tr("ネットワーク接続を確認してから、ページを再読み込みしてください。"),
                    technicalDetail: detail,
                    iconName: "wifi.slash"
                )
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("サーバーが見つかりません"),
                    message: host.isEmpty
                        ? L10n.tr("アドレスのスペルやDNS設定を確認してください。")
                        : L10n.tr("「\(host)」のサーバーIPアドレスが見つかりませんでした。"),
                    technicalDetail: detail,
                    iconName: "network.slash"
                )
            case NSURLErrorCannotConnectToHost:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("サーバーに接続できませんでした"),
                    message: host.isEmpty
                        ? L10n.tr("サーバーが応答していないか、接続が拒否されました。")
                        : L10n.tr("「\(host)」への接続が拒否されたか、応答がありませんでした。"),
                    technicalDetail: detail,
                    iconName: "bolt.horizontal.circle"
                )
            case NSURLErrorTimedOut:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("接続がタイムアウトしました"),
                    message: host.isEmpty
                        ? L10n.tr("サーバーからの応答に時間がかかりすぎています。")
                        : L10n.tr("「\(host)」からの応答が時間内に返ってきませんでした。"),
                    technicalDetail: detail,
                    iconName: "clock.badge.exclamationmark"
                )
            case NSURLErrorNetworkConnectionLost:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("ネットワーク接続が切断されました"),
                    message: L10n.tr("読み込みの途中で接続が切れました。再読み込みをお試しください。"),
                    technicalDetail: detail,
                    iconName: "wifi.exclamationmark"
                )
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return TabLoadError(
                    url: resolvedURL,
                    domain: nsError.domain,
                    code: nsError.code,
                    title: L10n.tr("安全な接続を確立できません（SSL証明書エラー）"),
                    message: host.isEmpty
                        ? L10n.tr("このサイトのセキュリティ証明書を検証できませんでした。")
                        : L10n.tr("「\(host)」のセキュリティ証明書が無効、または信頼されていません。"),
                    technicalDetail: detail,
                    iconName: "lock.trianglebadge.exclamationmark"
                )
            default:
                break
            }
        }

        return TabLoadError(
            url: resolvedURL,
            domain: nsError.domain,
            code: nsError.code,
            title: L10n.tr("ページを読み込めませんでした"),
            message: nsError.localizedDescription,
            technicalDetail: detail,
            iconName: "exclamationmark.triangle"
        )
    }
}
