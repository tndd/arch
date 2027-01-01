import Foundation

/// 読み込み中のタブごとに持つ、画面に出ない実行時の状態。保存はしない。
/// 1 か所にまとめ、タブの WebView を外すときに消し忘れが起きないようにする。
internal struct TabActivity {
    /// 無音の裏タブとして休止処理を済ませたか。状態が変わったときだけ書き込むために使う。
    var isSilentlyBackgrounded = false
    /// 5 分放置でアニメーションを止めたか。
    var isAnimationFrozen = false
    /// 「休止を見送った」記録を残したか。毎分の確認で同じ記録を繰り返さない。
    var hasLoggedPowerKeep = false
    /// 直前の確認で音が出ていたか、スリープ抑止を持っていたか。変化だけを記録するために使う。
    var wasAudible = false
    var heldSleepDisabler = false
    /// 最後に音を観測した時刻。一瞬の無音で再生中のタブを止めないために使う。
    var lastAudibleAt: Date?
    /// 次の URL 変化に付ける操作の種別（back / forward / reload / typed）。
    var pendingNavigation: (kind: String, at: Date)?
    /// 凍結前の確認で収まらなかった時刻。すぐには確認し直さない。
    var favoriteSettleFailedAt: Date?

    var displayHoldTask: Task<Void, Never>?
    var favoriteSettleTask: Task<Void, Never>?
    var loadMeasureTask: Task<Void, Never>?

    func cancelTasks() {
        displayHoldTask?.cancel()
        favoriteSettleTask?.cancel()
        loadMeasureTask?.cancel()
    }
}

internal struct TabActivityTable {
    private var storage: [UUID: TabActivity] = [:]

    subscript(id: UUID) -> TabActivity {
        get { storage[id] ?? TabActivity() }
        set { storage[id] = newValue }
    }

    mutating func discard(_ id: UUID) {
        storage.removeValue(forKey: id)?.cancelTasks()
    }

    func ids(where flag: KeyPath<TabActivity, Bool>) -> Set<UUID> {
        Set(storage.lazy.filter { $0.value[keyPath: flag] }.map(\.key))
    }

    /// `ids` のタブだけ旗を立て、ほかは下ろす。
    mutating func assign(_ flag: WritableKeyPath<TabActivity, Bool>, to ids: Set<UUID>) {
        for id in self.ids(where: flag).subtracting(ids) { storage[id]?[keyPath: flag] = false }
        for id in ids { self[id][keyPath: flag] = true }
    }
}
