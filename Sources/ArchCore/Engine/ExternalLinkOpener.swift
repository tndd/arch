import AppKit
import Foundation

/// `mailto:` や `zoommtg:` など、WebKit が表示できないリンクを対応アプリへ渡す。
/// ページが勝手にアプリを起動できないよう、必ず利用者に確認する。
@MainActor
internal final class ExternalLinkOpener {
    static let shared = ExternalLinkOpener()

    private static let browserSchemes: Set<String> = [
        "http", "https", "file", "about", "data", "blob", "javascript", "applewebdata"
    ]

    /// テスト用の差し替え口。本番は確認画面を出す。
    var confirm: (@MainActor (_ url: URL, _ source: String, _ appName: String, _ window: NSWindow?) async -> Bool)?
    var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    var applicationName: @MainActor (URL) -> String? = { url in
        NSWorkspace.shared.urlForApplication(toOpen: url)
            .map { FileManager.default.displayName(atPath: $0.path) }
    }

    /// 確認画面の表示中に届いた依頼は捨てる。連続起動で操作を塞がれないため。
    private var isAsking = false

    static func isExternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !browserSchemes.contains(scheme)
    }

    func request(_ url: URL, from sourceURL: URL?, in window: NSWindow?) {
        guard Self.isExternal(url), !isAsking, let appName = applicationName(url) else { return }
        isAsking = true
        let source = sourceURL?.host ?? L10n.tr("このページ")
        Task { @MainActor in
            defer { isAsking = false }
            let allowed: Bool
            if let confirm {
                allowed = await confirm(url, source, appName, window)
            } else {
                allowed = await Self.presentConfirmation(source: source, appName: appName, in: window)
            }
            if allowed { open(url) }
        }
    }

    private static func presentConfirmation(source: String, appName: String, in window: NSWindow?) async -> Bool {
        guard let window else { return false }
        let alert = NSAlert()
        alert.messageText = L10n.tr("「\(appName)」を開きますか？")
        alert.informativeText = L10n.tr("\(source) がこのアプリを開こうとしています。")
        alert.addButton(withTitle: L10n.tr("開く"))
        alert.addButton(withTitle: L10n.tr("キャンセル"))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
