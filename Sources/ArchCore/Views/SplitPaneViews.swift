import AppKit
import SwiftUI

/// 1 つのタブを映す面。分割していないときは画面全体、分割中は左右それぞれに使う。
internal struct WebPaneView: View {
    let store: BrowserStore
    /// 映すタブ。分割していないときは nil で、表示の切り替わり（読み込み待ちの間は前のタブを残す）に従う。
    let splitTabID: UUID?
    let warmingTabs: [ManagedWebTab]
    let cornerRadius: CGFloat

    private var displayed: ManagedWebTab? {
        splitTabID.map { store.splitPane($0) } ?? store.displayedManagedTab
    }

    private var showsBackdrop: Bool {
        if let splitTabID { return !store.contentReadyTabIDs.contains(splitTabID) }
        return displayed == nil
    }

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let tabID = splitTabID ?? store.activeTab?.id

        ZStack(alignment: .top) {
            WebViewContainer(
                managedTab: displayed,
                deferAttachment: store.isFullScreenTransitionInProgress,
                warmingTabs: warmingTabs,
                cornerRadius: cornerRadius,
                maxRetainedHiddenWebViews: store.effectiveMaxRetainedHiddenWebViews
            )
            .equatable()

            if showsBackdrop {
                // 読み込み前の白い面や、後ろで待機中のページを見せない。
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    store.activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                                    store.activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    if store.activeTab == nil {
                        EmptyCanvasView(store: store)
                    }
                }
            }

            if let tabID {
                PageLoadErrorOverlayView(store: store, tabID: tabID, cornerRadius: cornerRadius)
                TopProgressBarOverlayView(store: store, tabID: tabID)
            }
        }
        .overlay {
            if let splitTabID {
                let isFocused = store.activeTab?.id == splitTabID
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isFocused
                            ? store.activeSpace.themeColor.accentColor(isDarkTheme: store.activeSpace.effectiveIsDark(isSystemDarkMode: isSystemDark))
                            : .black.opacity(0.24),
                        lineWidth: isFocused ? 1.5 : 0.75
                    )
                    .allowsHitTesting(false)
            }
        }
        .background {
            if let splitTabID {
                PaneFocusMonitorView {
                    if store.activeTab?.id != splitTabID { store.selectTab(splitTabID) }
                }
            }
        }
    }
}

/// 左右の幅を変えるつまみ。
internal struct SplitDividerView: View {
    static let width: CGFloat = 8
    let store: BrowserStore
    let totalWidth: CGFloat
    @State private var startRatio: Double?
    @State private var isHovered = false

    var body: some View {
        Capsule()
            .fill(.white.opacity(isHovered || startRatio != nil ? 0.55 : 0.18))
            .frame(width: 3, height: 36)
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
                if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startRatio ?? store.activeSplit?.ratio ?? 0.5
                        startRatio = start
                        store.setSplitRatio(start + value.translation.width / max(1, totalWidth))
                    }
                    .onEnded { _ in startRatio = nil }
            )
            .onTapGesture(count: 2) { store.setSplitRatio(0.5) }
            .accessibilityLabel(L10n.tr("分割の幅"))
            .accessibilityValue("\(Int(((store.activeSplit?.ratio ?? 0.5) * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.05 : -0.05
                store.setSplitRatio((store.activeSplit?.ratio ?? 0.5) + step)
            }
    }
}

/// 面の中のクリックを、ページへ渡す前に知らせる。クリック自体はそのままページへ届く。
private struct PaneFocusMonitorView: NSViewRepresentable {
    let onMouseDown: @MainActor () -> Void

    func makeNSView(context: Context) -> PaneFocusMonitorNSView { PaneFocusMonitorNSView() }

    func updateNSView(_ view: PaneFocusMonitorNSView, context: Context) { view.onMouseDown = onMouseDown }
}

private final class PaneFocusMonitorNSView: NSView {
    var onMouseDown: (@MainActor () -> Void)?
    nonisolated(unsafe) private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)),
                  // 上に重なったパネルやメニューへのクリックでは切り替えない。
                  window.contentView?.hitTest(event.locationInWindow)?.isInsideWebHost == true else { return event }
            onMouseDown?()
            return event
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

private extension NSView {
    var isInsideWebHost: Bool {
        var view: NSView? = self
        while let current = view {
            if current is OpaqueWebHostNSView { return true }
            view = current.superview
        }
        return false
    }
}
