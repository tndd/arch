import AppKit
import Foundation
@preconcurrency import WebKit

public struct HTTPAuthCredentials: Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public enum AuthChallengeRoutingDecision: Equatable, Sendable {
    case presentHTTPAuthDialog(host: String, realm: String?, method: String)
    case performDefaultHandling
}

/// Shared AppKit sheet presenters and routing helpers for `window.prompt()` and
/// HTTP Basic / Digest authentication challenges across main tabs and popups (#80).
@MainActor
public enum WebDialogPresenter {
    public static func presentOpenPanel(
        _ parameters: WKOpenPanelParameters,
        in window: NSWindow?,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        guard let window else {
            completionHandler(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.resolvesAliases = true
        panel.beginSheetModal(for: window) { response in
            let urls = (response == .OK) ? panel.urls : nil
            Task { @MainActor in
                completionHandler(urls)
            }
        }
    }

    public static func classifyAuthChallenge(
        authenticationMethod: String,
        host: String,
        realm: String?
    ) -> AuthChallengeRoutingDecision {
        if authenticationMethod == NSURLAuthenticationMethodHTTPBasic
            || authenticationMethod == NSURLAuthenticationMethodHTTPDigest {
            return .presentHTTPAuthDialog(host: host, realm: realm, method: authenticationMethod)
        }
        return .performDefaultHandling
    }

    public static func resolveAuthChallenge(
        _ challenge: URLAuthenticationChallenge,
        in window: NSWindow?,
        customPresenter: (@MainActor (_ host: String, _ realm: String?, _ previousFailureCount: Int) async -> HTTPAuthCredentials?)? = nil
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        switch classifyAuthChallenge(
            authenticationMethod: space.authenticationMethod,
            host: space.host,
            realm: space.realm
        ) {
        case .performDefaultHandling:
            return (.performDefaultHandling, nil)
        case .presentHTTPAuthDialog(let host, let realm, _):
            let creds: HTTPAuthCredentials?
            if let customPresenter {
                creds = await customPresenter(host, realm, challenge.previousFailureCount)
            } else {
                creds = await presentHTTPAuthDialog(
                    host: host,
                    realm: realm,
                    previousFailureCount: challenge.previousFailureCount,
                    in: window
                )
            }
            guard let creds else {
                return (.cancelAuthenticationChallenge, nil)
            }
            let credential = URLCredential(
                user: creds.username,
                password: creds.password,
                persistence: .forSession
            )
            return (.useCredential, credential)
        }
    }

    public static func presentJavaScriptPrompt(
        prompt: String,
        defaultText: String?,
        host: String?,
        in window: NSWindow?
    ) async -> String? {
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = (host?.isEmpty == false) ? host! : "Arch"
        alert.informativeText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: L10n.tr("キャンセル"))

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = defaultText ?? ""
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        let response = await alert.beginSheetModal(for: window)
        return response == .alertFirstButtonReturn ? input.stringValue : nil
    }

    public static func presentHTTPAuthDialog(
        host: String,
        realm: String?,
        previousFailureCount: Int,
        in window: NSWindow?
    ) async -> HTTPAuthCredentials? {
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = L10n.tr("\(host) にサインイン")
        var details: [String] = []
        if let realm, !realm.isEmpty {
            details.append(L10n.tr("レルム: \(realm)"))
        }
        if previousFailureCount > 0 {
            details.append(L10n.tr("認証に失敗しました。ユーザー名とパスワードを確認してください。"))
        } else {
            details.append(L10n.tr("ユーザー名とパスワードを入力してください。"))
        }
        alert.informativeText = details.joined(separator: "\n")
        alert.addButton(withTitle: L10n.tr("ログイン"))
        alert.addButton(withTitle: L10n.tr("キャンセル"))

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 58))
        let usernameField = NSTextField(frame: NSRect(x: 0, y: 32, width: 280, height: 24))
        usernameField.placeholderString = L10n.tr("ユーザー名")
        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        passwordField.placeholderString = L10n.tr("パスワード")
        usernameField.nextKeyView = passwordField
        container.addSubview(usernameField)
        container.addSubview(passwordField)

        alert.accessoryView = container
        alert.window.initialFirstResponder = usernameField

        let response = await alert.beginSheetModal(for: window)
        guard response == .alertFirstButtonReturn else {
            return nil
        }
        return HTTPAuthCredentials(
            username: usernameField.stringValue,
            password: passwordField.stringValue
        )
    }
}
