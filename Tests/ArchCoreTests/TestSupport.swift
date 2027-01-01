import Network
import Foundation

/// テスト層の有効・無効を一元管理するヘルパー。
/// - デフォルト（環境変数未指定）: Pure + Integration + Heavy をすべて実行
/// - `ARCH_SKIP_SLOW_TESTS=1`: Heavy 層（同梱 15 万件 AdBlock 検証・YouTube レイアウト監査）をスキップ
/// - `ARCH_RUN_LIVE_YOUTUBE=1`: 実際の YouTube ページに対するライブ監査を有効化
/// - `ARCH_VIDEO_QA=<path or url>`: 実ウィンドウ・Space 遷移を伴う動画 QA を有効化
enum TestTiers {
    static var isHeavyEnabled: Bool {
        ProcessInfo.processInfo.environment["ARCH_SKIP_SLOW_TESTS"] != "1"
    }

    static var isLiveYouTubeEnabled: Bool {
        ProcessInfo.processInfo.environment["ARCH_RUN_LIVE_YOUTUBE"] != nil
    }

    static var isVideoQAEnabled: Bool {
        ProcessInfo.processInfo.environment["ARCH_VIDEO_QA"] != nil
    }
}

/// 読み込み完了の後もしばらく白紙で、データが届いてから本文を出すページを返すローカルサーバー。
final class SlowPageServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.arch.slowpage")

    private init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    static func start() async throws -> SlowPageServer {
        let server = try SlowPageServer()
        server.listener.newConnectionHandler = { [queue = server.queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                guard let data, let request = String(data: data, encoding: .utf8) else { return }
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body: String
                var delay = 0
                switch path {
                case let path where path.hasPrefix("/late"):
                    body = "<!doctype html><body><h1 style=\"font-size:64px\">遅れて届く画面</h1></body>"
                    delay = 1500
                case "/settle":
                    body = """
                    <!doctype html><body><script>
                    fetch('/data').then(r => r.text()).then(t => { document.body.innerHTML = '<h1 style="font-size:64px">' + t + '</h1>' })
                    </script></body>
                    """
                case "/data":
                    body = "本文が届いた"
                    delay = 1500
                case "/relay":
                    body = "<!doctype html><body><script>setTimeout(() => location.replace('/app'), 1500)</script></body>"
                case "/app":
                    body = "<!doctype html><body><h1 style=\"font-size:64px\">アプリの画面</h1></body>"
                default:
                    body = ""
                }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            server.listener.stateUpdateHandler = { [weak listener = server.listener] state in
                if case .ready = state {
                    listener?.stateUpdateHandler = nil
                    continuation.resume()
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)\(path)")!
    }

    func stop() {
        listener.cancel()
    }
}
