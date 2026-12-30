import AppKit
import SwiftUI
@preconcurrency import WebKit

/// SwiftUI bridge hosting `OpaqueWebHostNSView` and coordinating deferred WebView attachment.
///
/// 関連コンポーネントは以下の責務別ファイルに分割されている (#151):
/// - `OpaqueWebHostNSView.swift`: AppKit WebView ホスト・リサイズ凍結・休眠退避
/// - `WindowChromeConfigurator.swift` / `WindowChromeConfigurator+FullScreen.swift`: ウィンドウ制御・全画面遷移・サイドバーホバー
/// - `WindowDragAndResizeViews.swift`: ウィンドウドラッグ領域・サイドバーリサイズハンドル
public struct WebViewContainer: NSViewRepresentable, Equatable {
    public let managedTab: ManagedWebTab?
    public let tabID: UUID?
    public let warmingTabs: [ManagedWebTab]
    public var deferAttachment = false
    public let warmingTabIDs: [UUID]
    public let cornerRadius: CGFloat
    public let maxRetainedHiddenWebViews: Int

    public init(
        managedTab: ManagedWebTab?,
        deferAttachment: Bool = false,
        warmingTabs: [ManagedWebTab] = [],
        cornerRadius: CGFloat = 8,
        maxRetainedHiddenWebViews: Int = OpaqueWebHostNSView.maxRetainedHiddenWebViews
    ) {
        self.managedTab = managedTab
        self.tabID = managedTab?.tabID
        self.deferAttachment = deferAttachment
        self.warmingTabs = warmingTabs
        self.warmingTabIDs = warmingTabs.map(\.tabID)
        self.cornerRadius = cornerRadius
        self.maxRetainedHiddenWebViews = maxRetainedHiddenWebViews
    }

    public nonisolated static func == (lhs: WebViewContainer, rhs: WebViewContainer) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.deferAttachment == rhs.deferAttachment
            && lhs.warmingTabIDs == rhs.warmingTabIDs
            && abs(lhs.cornerRadius - rhs.cornerRadius) < 0.01
            && lhs.maxRetainedHiddenWebViews == rhs.maxRetainedHiddenWebViews
    }

    public func makeNSView(context: Context) -> OpaqueWebHostNSView {
        let host = OpaqueWebHostNSView(cornerRadius: cornerRadius)
        host.maxRetainedHiddenWebViewsLimit = maxRetainedHiddenWebViews
        return host
    }

    public func updateNSView(_ nsView: OpaqueWebHostNSView, context: Context) {
        if abs(nsView.hostCornerRadius - cornerRadius) > 0.01 {
            nsView.hostCornerRadius = cornerRadius
        }
        nsView.maxRetainedHiddenWebViewsLimit = maxRetainedHiddenWebViews
        // WebKitの再接続はSwiftUIのレイアウト処理後に行う。連続切替では最後の要求だけを採用する。
        nsView.attachmentDeferred = deferAttachment
        nsView.displayRevision &+= 1
        guard !deferAttachment, !nsView.isFullScreenResizeFrozen else { return }
        let revision = nsView.displayRevision
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView,
                  nsView.displayRevision == revision,
                  !nsView.attachmentDeferred,
                  !nsView.isFullScreenResizeFrozen else { return }
            nsView.displayWebView(managedTab?.webView, warmingWebViews: warmingTabs.map(\.webView))
        }
    }
}
