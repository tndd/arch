import AppKit
import SwiftUI

/// ライブラリドロワーとサイドバーの入れ違いアニメーションで共有するイージング。
internal enum LibraryDrawerAnimation {
    static let historyDuration = 0.28
    /// 履歴は全幅を滑らせず、短い移動とフェードで開閉する (#172)。
    static let historyTravel: CGFloat = 40
    // 最高速を端点から約27ms内側に置き、最初・最後の端数フレームに依存させない。
    private static let first = (x: 0.24, y: 0.72)
    private static let second = (x: 0.17, y: 1.0)
    static let historySlide = Animation.timingCurve(first.x, first.y, second.x, second.y, duration: historyDuration)
    static let historyClose = Animation.timingCurve(
        1 - second.x, 1 - second.y, 1 - first.x, 1 - first.y, duration: historyDuration
    )
    static let curve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.20)

    static func transition(for section: LibrarySection, opening: Bool) -> Animation {
        guard section == .history else { return curve }
        return opening ? historySlide : historyClose
    }
}

/// サイドバー右スワイプ引き出し・履歴ドロワー左スワイプ閉じのリアルタイム進捗を
/// `MainWindowView` 本体を再評価せずに共有するための軽量観測状態。
@Observable
@MainActor
public final class LibraryDrawerGestureState {
    /// 左端スペースから右スワイプで履歴を引き出している進捗（`0.0`〜`1.0`）。
    public var interactivePullProgress: CGFloat = 0
    /// 履歴ドロワー上で左スワイプして閉じている進捗（`0.0`〜`1.0`）。
    public var interactiveDismissProgress: CGFloat = 0

    public init() {}

    public var isInteractivePulling: Bool {
        interactivePullProgress > 0.001
    }

    public var isInteractiveDismissing: Bool {
        interactiveDismissProgress > 0.001
    }

    public var isInteracting: Bool {
        isInteractivePulling || isInteractiveDismissing
    }

    /// ドロワーの表示進捗（`0.0` = 完全閉、`1.0` = 完全開）。
    public func effectiveProgress(isPresented: Bool) -> CGFloat {
        if isPresented {
            return max(0, min(1, 1 - interactiveDismissProgress))
        }
        return max(0, min(1, interactivePullProgress))
    }
}

/// 履歴ドロワー開閉時にレイアウト幅（および WKWebView サイズ）を一切変えず、
/// 履歴ドロワーが重なる間、下のサイドバーの操作を止める観測分離ラッパー。
/// サイドバーは動かさない。パネルと別々に動かすと、途中で止まって見えるため (#172)。
internal struct SidebarDrawerSwapWrapper<Content: View>: View {
    let store: BrowserStore
    let gestureState: LibraryDrawerGestureState
    @ViewBuilder let content: () -> Content

    var body: some View {
        let progress = gestureState.effectiveProgress(isPresented: store.isHistoryDrawerPresented)
        content()
            .allowsHitTesting(progress < 0.01)
    }
}

internal extension View {
    @ViewBuilder
    func clippedIf(_ condition: Bool) -> some View {
        if condition {
            self.clipped()
        } else {
            self
        }
    }
}

/// ドロワーの移動とフェード。準備中の見えないパネルは、サイドバーの操作を奪わないよう画面外に置く。
/// 退避位置は補間しないため、表示の瞬間は移動距離の始点から動き出す。
internal struct DrawerMotion: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let travel: CGFloat
    let fades: Bool
    let parked: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .offset(x: parked ? -760 : -travel * (1 - progress))
            .animation(nil, value: parked)
            .opacity(fades ? Double(progress) : 1)
    }
}

internal struct LibraryDrawerOverlayView: View {
    @State private var retainHistoryPanel = false
    @State private var preparationDelayElapsed = false
    @State private var historyPanelMounted = false
    let store: BrowserStore
    let gestureState: LibraryDrawerGestureState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var drawerWidth: CGFloat {
        switch store.activeLibrarySection {
        case .downloads: return 460
        case .spaces, .history, .activity: return 760
        }
    }

    var body: some View {
        let isPresented = store.isHistoryDrawerPresented
        let isVisible = isPresented || gestureState.isInteractivePulling
        let progress = gestureState.effectiveProgress(isPresented: isPresented)
        let isInteracting = gestureState.isInteracting
        let showingHistory = isVisible && store.activeLibrarySection == .history
        let closingHistory = !isVisible && retainHistoryPanel
        let source = isVisible ? nil : store.history.preparationSource
        let prepared = historyPanelMounted && source != nil && store.history.timelineCaches[.history]?.key == source

        let fades = prepared || store.activeLibrarySection == .history
        let travel = fades ? LibraryDrawerAnimation.historyTravel : drawerWidth

        ZStack(alignment: .leading) {
            if isVisible {
                Color.black.opacity(0.24 * Double(progress))
                    .ignoresSafeArea()
                    .allowsHitTesting(isPresented && !gestureState.isInteractiveDismissing)
                    .onTapGesture {
                        store.isHistoryDrawerPresented = false
                    }
                    .transition(.opacity)
            }

            if isVisible || closingHistory || prepared {
                LibraryDrawerView(store: store, drawerGestureState: gestureState, preparingHistory: prepared)
                    .ignoresSafeArea(.container, edges: .top)
                    .environment(\.faviconCacheOnly, prepared)
                    .modifier(DrawerMotion(progress: progress, travel: travel, fades: fades, parked: prepared))
                    .id(fades)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .transition(fades ? .offset(x: -travel).combined(with: .opacity) : .move(edge: .leading))
            }
        }
        .animation(
            reduceMotion || isInteracting ? nil : LibraryDrawerAnimation.transition(for: store.activeLibrarySection, opening: isVisible),
            value: isVisible
        )
        // 閉じるときも同じパネルを終端まで動かして消す。
        // 退場トランジションに任せず、終端を描いてから検索・選択状態ごと破棄する。
        .task(id: showingHistory) {
            if showingHistory {
                retainHistoryPanel = true
            } else if retainHistoryPanel {
                if !reduceMotion {
                    do { try await Task.sleep(for: .seconds(LibraryDrawerAnimation.historyDuration) + .milliseconds(60)) }
                    catch { return }
                }
                retainHistoryPanel = false
            }
        }
        // 待機は準備可否だけで管理する。タイトル差分で履歴の版が進んでも延長しない。
        .task(id: source != nil) {
            historyPanelMounted = false
            preparationDelayElapsed = false
            guard source != nil else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            preparationDelayElapsed = true
        }
        .task(id: preparationDelayElapsed && !prepared ? source : nil) {
            guard preparationDelayElapsed, !prepared, let source else { return }
            // キャッシュ自体は監視対象外なので、初回解析が終わった時点で表示側に通知する。
            historyPanelMounted = false
            await store.history.prepareIfNeeded()
            guard !Task.isCancelled, store.history.preparationSource == source,
                  store.history.timelineCaches[.history]?.key == source else { return }
            historyPanelMounted = true
        }
    }
}
