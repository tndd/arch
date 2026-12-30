import Foundation

/// タブの自動リトライおよびキャンセル復旧タスクを一元管理するコントローラ (#149)。
/// - コールドスタート時の一時タイムアウト再試行（#90）
/// - 上流プロキシの一時的 HTTP 502/503/504 再試行（#130）
/// - `NSURLErrorCancelled` 後の初期ロード確定復旧（350ms）
///
/// すべての待機 `Task` を一箇所に集約することで、新しいナビゲーション開始・手動遷移・
/// 停止・破棄時のキャンセル漏れによる古い URL の上書きロードを構造的に防止する。
@MainActor
internal final class NavigationRetryController {
    let maxColdStartRetries: Int
    let maxTransientProxyRetries: Int
    let coldStartRetryDelay: Duration
    let transientProxyRetryDelay: Duration
    let cancelledLoadRecoveryDelay: Duration

    private(set) var coldStartRetryCount: Int = 0
    private(set) var transientProxyRetryCount: Int = 0

    private var coldStartRetryTask: Task<Void, Never>?
    private var transientProxyRetryTask: Task<Void, Never>?
    private var cancelledLoadRecoveryTask: Task<Void, Never>?

    init(
        maxColdStartRetries: Int = 1,
        maxTransientProxyRetries: Int = 2,
        coldStartRetryDelay: Duration = .milliseconds(350),
        transientProxyRetryDelay: Duration = .milliseconds(250),
        cancelledLoadRecoveryDelay: Duration = .milliseconds(350)
    ) {
        self.maxColdStartRetries = maxColdStartRetries
        self.maxTransientProxyRetries = maxTransientProxyRetries
        self.coldStartRetryDelay = coldStartRetryDelay
        self.transientProxyRetryDelay = transientProxyRetryDelay
        self.cancelledLoadRecoveryDelay = cancelledLoadRecoveryDelay
    }

    var hasPendingTransientProxyRetry: Bool {
        transientProxyRetryTask != nil
    }

    var hasPendingColdStartRetry: Bool {
        coldStartRetryTask != nil
    }

    var hasPendingCancelledLoadRecovery: Bool {
        cancelledLoadRecoveryTask != nil
    }

    /// キャンセルされた初期ロード後に代替ナビゲーションが来ない場合だけ復旧コールバックを実行する。
    func scheduleCancelledLoadRecovery(action: @escaping @MainActor () -> Void) {
        cancelledLoadRecoveryTask?.cancel()
        let delay = cancelledLoadRecoveryDelay
        cancelledLoadRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.cancelledLoadRecoveryTask = nil
            action()
        }
    }

    /// コールドスタート時の一時エラー再試行を予約する。上限到達時は `nil` を返す。
    @discardableResult
    func scheduleColdStartRetry(action: @escaping @MainActor () -> Void) -> Int? {
        guard coldStartRetryCount < maxColdStartRetries else { return nil }
        coldStartRetryCount += 1
        let attempt = coldStartRetryCount
        coldStartRetryTask?.cancel()
        let delay = coldStartRetryDelay
        coldStartRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.coldStartRetryTask = nil
            action()
        }
        return attempt
    }

    /// 上流プロキシの一時 502/503/504 再試行を予約する。上限到達時は `nil` を返す。
    @discardableResult
    func scheduleTransientProxyRetry(action: @escaping @MainActor () -> Void) -> Int? {
        guard transientProxyRetryCount < maxTransientProxyRetries else { return nil }
        transientProxyRetryCount += 1
        let attempt = transientProxyRetryCount
        transientProxyRetryTask?.cancel()
        let delay = transientProxyRetryDelay
        transientProxyRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.transientProxyRetryTask = nil
            action()
        }
        return attempt
    }

    /// `didStartProvisionalNavigation` 到達時の整理。
    /// 待機中のリトライタスクが残っていれば別遷移で上書きされたとみなしてキャンセルする。
    /// すでに発火済みのリトライ自身が開始した遷移では試行回数カウンタを保持する。
    func onProvisionalNavigationStarted() {
        cancelCancelledLoadRecovery()
        coldStartRetryTask?.cancel()
        coldStartRetryTask = nil
        if transientProxyRetryTask != nil {
            transientProxyRetryTask?.cancel()
            transientProxyRetryTask = nil
            transientProxyRetryCount = 0
        }
    }

    /// `didCommit` 到達時の整理。待機タスクを全停止しプロキシ 503 再試行カウンタをリセットする。
    func onNavigationCommitted() {
        cancelPendingTasks()
        transientProxyRetryCount = 0
    }

    /// ユーザー操作による明示的な遷移・再読み込み・停止時の整理。
    func cancelForUserNavigation() {
        cancelPendingTasks()
        transientProxyRetryCount = 0
    }

    /// 初期ロード完了・確定時にキャンセル復旧タスクを止める。
    func cancelCancelledLoadRecovery() {
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
    }

    /// 待機中のすべてのタスクをキャンセルする（`didFinish` / `teardown` 等）。
    func cancelPendingTasks() {
        cancelledLoadRecoveryTask?.cancel()
        cancelledLoadRecoveryTask = nil
        coldStartRetryTask?.cancel()
        coldStartRetryTask = nil
        transientProxyRetryTask?.cancel()
        transientProxyRetryTask = nil
    }
}
