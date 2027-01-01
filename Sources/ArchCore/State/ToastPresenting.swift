import Foundation

/// 画面下の短い通知を出せるもの。
@MainActor
internal protocol ToastPresenting: AnyObject {
    func showToast(_ message: String, actionTitle: String?, action: (@MainActor () -> Void)?)
}

extension ToastPresenting {
    func presentToast(_ message: String) { showToast(message, actionTitle: nil, action: nil) }
}
