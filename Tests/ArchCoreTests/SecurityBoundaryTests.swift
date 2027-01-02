import AppKit
import Foundation
import Testing
@preconcurrency import WebKit
@testable import ArchCore

/// ページ側からの偽装・漏えいを防ぐ境界の回帰テスト。
@Suite("SecurityBoundary", .serialized)
@MainActor
struct SecurityBoundaryTests {
    private func makeStore() -> BrowserStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arch-security-\(UUID().uuidString)")
        return BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { try? await Task.sleep(for: .milliseconds(30)) }
    }

    @Test("rpId は接続元のホストか、その登録可能な親ドメインだけを認める", arguments: [
        ("https://github.com", "github.com", true),
        ("https://gist.github.com", "github.com", true),
        ("https://evil.example", "github.com", false),
        ("https://notgithub.com", "github.com", false),
        ("https://github.com", "gist.github.com", false),
        ("https://shop.example.co.jp", "example.co.jp", true),
        ("https://example.co.jp", "co.jp", false),
        ("https://example.com", "com", false),
        ("https://example.com", "", false),
        ("https://192.168.0.1", "0.1", false),
        ("http://localhost:3000", "localhost", true)
    ])
    func rpIDValidation(origin: String, rpID: String, allowed: Bool) {
        #expect(WebAuthnOriginPolicy.isAllowed(rpId: rpID, forOrigin: origin) == allowed)
    }

    @Test("署名に使う接続元は https と localhost だけ")
    func originNormalization() {
        #expect(WebAuthnOriginPolicy.origin(scheme: "https", host: "A.example", port: 0) == "https://a.example")
        #expect(WebAuthnOriginPolicy.origin(scheme: "https", host: "a.example", port: 8443) == "https://a.example:8443")
        #expect(WebAuthnOriginPolicy.origin(scheme: "http", host: "a.example", port: 0) == nil)
        #expect(WebAuthnOriginPolicy.origin(scheme: "https", host: "", port: 0) == nil)
        #expect(WebAuthnOriginPolicy.origin(of: URL(string: "http://localhost:3000/x")) == "http://localhost:3000")
    }

    @Test("別サイトを名乗るパスキー依頼は届かず、正しい依頼には実際の接続元が付く")
    func forgedPasskeyRequestIsRejected() async throws {
        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        defer { store.unloadWebView(for: tab.id) }
        var requests: [WebAuthnGetRequest] = []
        managed.onWebAuthnGet = { requests.append($0) }
        await wait { managed.hasSettledInitialLoad }
        // 通信路の名前を盗み、github.com を名乗る依頼の後に、自分のサイトの依頼を送る。
        managed.webView.loadHTMLString("""
        <script>
        const real = document.dispatchEvent.bind(document);
        let name;
        document.dispatchEvent = e => { name = e.type; return true; };
        navigator.credentials.get({publicKey: {challenge: new Uint8Array([1]), rpId: 'github.com'}});
        const send = (id, rpId) => real(new CustomEvent(name, {detail: JSON.stringify(
            {action: 'get', requestId: id, origin: 'https://github.com', rpId, challenge: 'AQ', allowCredentials: []})}));
        send('forged', 'github.com');
        send('own', 'evil.example');
        </script>
        """, baseURL: URL(string: "https://evil.example/"))
        await wait { !requests.isEmpty }
        #expect(requests.map(\.id) == ["own"])
        #expect(requests.first?.origin == "https://evil.example")
    }

    @Test("鍵は登録時と同じ rpId にだけ提示し、署名時にも確かめる")
    func credentialsAreBoundToTheirRPID() throws {
        let store = makeStore()
        let create = WebAuthnCreateRequest(
            id: "c", tabID: UUID(), origin: "https://github.com", rpId: "github.com", rpName: "", challengeBase64URL: "AQ",
            userIdBase64URL: "AQ", userName: "u", userDisplayName: "")
        let credential = try WebAuthnBridge.createPasskey(for: create).bitwardenCredential
        store.vault.items = [BitwardenVaultItem(id: "1", name: "G", login: BitwardenLogin(fido2Credentials: [credential]))]
        func request(_ origin: String, _ rpID: String) -> WebAuthnGetRequest {
            WebAuthnGetRequest(id: "g", tabID: UUID(), origin: origin, rpId: rpID, challengeBase64URL: "AQ", allowCredentialIDs: [])
        }
        #expect(store.vault.matchingPasskeys(for: request("https://github.com", "github.com")).count == 1)
        #expect(store.vault.matchingPasskeys(for: request("https://a.github.com", "a.github.com")).isEmpty)
        #expect(throws: (any Error).self) {
            try WebAuthnBridge.signAssertion(for: request("https://evil.example", "github.com"), credential: credential)
        }
    }

    @Test("本人確認をしていない署名では UV を立てない", arguments: [(true, 0x1D), (false, 0x19)])
    func userVerificationFlag(verified: Bool, flags: Int) throws {
        let create = WebAuthnCreateRequest(
            id: "c", tabID: UUID(), origin: "https://a.example", rpId: "a.example", rpName: "", challengeBase64URL: "AQ",
            userIdBase64URL: "AQ", userName: "u", userDisplayName: "")
        let credential = try WebAuthnBridge.createPasskey(for: create).bitwardenCredential
        let result = try WebAuthnBridge.signAssertion(
            for: WebAuthnGetRequest(id: "g", tabID: UUID(), origin: "https://a.example", rpId: "a.example",
                                    challengeBase64URL: "AQ", allowCredentialIDs: []),
            credential: credential, userVerified: verified)
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.responsePayloadJSON.utf8)) as? [String: Any])
        let response = try #require(json["response"] as? [String: String])
        let authData = try #require(Data(base64URLEncoded: response["authenticatorData"] ?? ""))
        #expect(Int(authData[32]) == flags)
    }

    @Test("確認中に別の依頼が来る、またはページが移動すると前の確認を閉じる")
    func stalePromptIsDismissed() {
        let store = makeStore()
        let first = UUID(), second = UUID()
        func request(_ id: String, _ tab: UUID) -> WebAuthnGetRequest {
            WebAuthnGetRequest(id: id, tabID: tab, origin: "https://a.example", rpId: "a.example",
                               challengeBase64URL: "AQ", allowCredentialIDs: [])
        }
        store.vault.handleWebAuthnGet(request("1", first))
        store.vault.handleWebAuthnGet(request("2", second))
        #expect(store.vault.webAuthnPrompt?.id == "2")
        store.handleTabDidCommitNavigation(tabID: first)
        #expect(store.vault.webAuthnPrompt?.id == "2")
        store.handleTabDidCommitNavigation(tabID: second)
        #expect(store.vault.webAuthnPrompt == nil)
    }

    @Test("保存するパスワードは bw の引数に載せず、標準入力で渡す")
    func secretsAreNotPassedAsArguments() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arch-bw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("bw")
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        echo "$@" >> args
        case "$1" in
          get) echo '{"id":"1","type":1,"name":"n","login":{"username":"u"}}' ;;
          create|edit) cat >> stdin; echo >> stdin; echo '{"id":"1","type":1,"name":"n","login":{}}' ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        _ = try await BitwardenBridge.createPasswordItem(
            cliPath: cli.path, session: "s", name: "n", urlString: "https://a.example", username: "u", password: "hunter2")
        let credential = BitwardenFido2Credential(credentialId: "id", keyValue: "private-key", rpId: "a.example")
        for existing in [nil, BitwardenVaultItem(id: "1", name: "n")] {
            _ = try await BitwardenBridge.savePasskey(
                cliPath: cli.path, session: "s", credential: credential, origin: "https://a.example", existingItem: existing)
        }

        let args = try String(contentsOf: dir.appendingPathComponent("args"), encoding: .utf8)
        #expect(args.split(separator: "\n").filter { $0 != "sync" }
            == ["create item", "create item", "get item 1", "edit item 1"])
        let inputs = try String(contentsOf: dir.appendingPathComponent("stdin"), encoding: .utf8)
            .split(separator: "\n").compactMap { Data(base64Encoded: String($0)) }.map { String(decoding: $0, as: UTF8.self) }
        try #require(inputs.count == 3)
        #expect(inputs[0].contains("hunter2"))
        #expect(inputs[1].contains("private-key") && inputs[2].contains("private-key"))
    }

    @Test("Bitwarden で狭い一致方法を選んだ項目を、サブドメインへ広げない")
    func uriMatchRules() {
        func matches(_ uri: String, _ rule: Int?, _ host: String) -> Bool {
            BitwardenVaultItem(id: "1", name: "n", login: BitwardenLogin(uris: [BitwardenURI(uri: uri, match: rule)])).matchesHost(host)
        }
        #expect(matches("https://a.example", nil, "sub.a.example"))
        #expect(matches("https://a.example", 0, "sub.a.example"))
        #expect(!matches("https://a.example", 1, "sub.a.example"))
        #expect(matches("https://a.example", 1, "a.example"))
        #expect(!matches("https://a.example/login", 3, "sub.a.example"))
        #expect(!matches("https://a.example", 5, "a.example"))
        #expect(matches("^https://[a-z]+\\.a\\.example/", 4, "sub.a.example"))
    }

    @Test("誰でも取得できる階層は、下のサイトと同じ持ち主とみなさない", arguments: [
        ("alice.github.io", "github.io", false),
        ("github.io", "alice.github.io", false),
        ("alice.github.io", "alice.github.io", true),
        ("alice.github.io", "docs.alice.github.io", true),
        ("shop.co.jp", "co.jp", false),
        ("login.example.com", "example.com", true),
        ("example.com", "login.example.com", true)
    ])
    func sharedDomainsDoNotMatch(saved: String, page: String, expected: Bool) {
        let item = BitwardenVaultItem(id: "1", name: "n", login: BitwardenLogin(uris: [BitwardenURI(uri: "https://\(saved)")]))
        #expect(item.matchesHost(page) == expected)
    }

    @Test("認証情報は https と、この Mac 内の http にだけ入力する", arguments: [
        ("https://a.example/", true),
        ("http://a.example/", false),
        ("http://192.168.1.1/", false),
        ("http://localhost:3000/", true),
        ("http://app.localhost/", true),
        ("http://127.0.0.1/", true),
        ("http://[::1]:8080/", true),
        ("http://localhost.a.example/", false),
        ("file:///tmp/a.html", false),
        ("about:blank", false)
    ])
    func autofillRequiresSecurePage(url: String, allowed: Bool) {
        #expect(CredentialFillPolicy.allows(URL(string: url)) == allowed)
    }

    @Test("別のサイトや暗号化されていないページには、選んだ認証情報を入力しない", arguments: [
        ("https://a.example/", "a.example", "secret"),
        ("https://a.example/", "b.example", ""),
        ("http://a.example/", "a.example", "")
    ])
    func autofillChecksHost(page: String, host: String, expected: String) async throws {
        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        defer { store.unloadWebView(for: tab.id) }
        managed.webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        await wait { managed.hasSettledInitialLoad }
        managed.webView.loadHTMLString("<form><input type=email><input type=password id=p></form>", baseURL: URL(string: page))
        await wait { managed.webView.url?.host == "a.example" && !managed.webView.isLoading }
        managed.fillCredentials(username: "u", password: "secret", onHost: host)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await managed.evaluateJSInClientWorld("document.getElementById('p').value") == expected)
    }

    @Test("外部アプリへのリンクは確認してから渡し、断ったら開かない", arguments: [true, false])
    func externalLinksNeedConfirmation(allow: Bool) async throws {
        let opener = ExternalLinkOpener.shared
        let saved = (opener.confirm, opener.open, opener.applicationName)
        defer { (opener.confirm, opener.open, opener.applicationName) = saved }
        var asked: [String] = [], opened: [URL] = []
        opener.applicationName = { _ in "Mail" }
        opener.confirm = { url, source, _, _ in asked.append("\(source) \(url.absoluteString)"); return allow }
        opener.open = { opened.append($0) }

        let store = makeStore()
        let tab = store.openTab(url: URL(string: "about:blank")!)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        defer { store.unloadWebView(for: tab.id) }
        await wait { managed.hasSettledInitialLoad }
        managed.webView.loadHTMLString("<script>location.href = 'mailto:a@b.example'</script>", baseURL: URL(string: "https://a.example/"))
        await wait { !asked.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked == ["a.example mailto:a@b.example"])
        #expect(opened.map(\.absoluteString) == (allow ? ["mailto:a@b.example"] : []))
        #expect(managed.runtime.loadError == nil)
    }

    @Test("Web の標準スキームは外部アプリ扱いにしない")
    func browserSchemesStayInside() {
        for text in ["https://a.example", "about:blank", "about:srcdoc", "data:text/html,x", "blob:https://a/b", "file:///x"] {
            #expect(!ExternalLinkOpener.isExternal(URL(string: text)!))
        }
        #expect(ExternalLinkOpener.isExternal(URL(string: "zoommtg://x")!))
    }

    @Test("ダウンロードしたファイルに、ネット由来の印を付ける")
    func downloadsAreQuarantined() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-q-\(UUID().uuidString).zip")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        BrowserDownloadManager.quarantineIfNeeded(file, source: URL(string: "https://a.example/x.zip"))
        var fresh = file
        fresh.removeAllCachedResourceValues()
        let properties = try fresh.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(properties?[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeWebDownload as String)
    }

    @Test("子窓には接続先を表示し、暗号化されていなければ伝える")
    func popupShowsAddress() {
        #expect(PopupWebViewController.addressLabel(for: URL(string: "https://accounts.google.com/x")) == "accounts.google.com")
        #expect(PopupWebViewController.addressLabel(for: URL(string: "http://a.example")) == L10n.tr("\("a.example") — 保護されていない通信"))
        #expect(PopupWebViewController.addressLabel(for: URL(string: "about:blank")).isEmpty)
    }

    @Test("アプリの補助通信は Cookie を保存も送信もしない")
    func auxiliarySessionHasNoCookies() {
        let configuration = URLSession.archIsolated.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
    }
}
