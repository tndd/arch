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
