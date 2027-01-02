import AppKit
import SwiftUI

/// ライブラリのパネルの寸法と、開閉にかける時間。
internal enum LibraryDrawerAnimation {
    /// クリックやショートカットでの開閉。
    static let response: TimeInterval = 0.32
    /// 指を離した後の着地。
    static let releaseResponse: TimeInterval = 0.26
    /// 開閉が終わるまでの目安。この間はタブのタイトルの変更をまとめる。
    static let settleDuration = 0.5
    static let shadowWidth: CGFloat = 32
    static let dimming: CGFloat = 0.24

    static func width(of section: LibrarySection) -> CGFloat {
        switch section {
        case .downloads: return 460
        case .spaces, .history, .activity: return 760
        }
    }

    /// 影まで画面の外に出す移動距離。
    static func travel(of section: LibrarySection) -> CGFloat {
        width(of: section) + shadowWidth
    }
}

/// パネルの開き具合（`0` = 閉、`1` = 開）。指の動きと開閉を、SwiftUI を毎コマ更新せずに土台へ伝える (#200)。
@Observable
@MainActor
public final class LibraryDrawerGestureState {
    /// 開き始めてから閉じ終わるまで。この間はパネルを残す。
    internal private(set) var isActive = false
    /// 指で引き出している間。
    @ObservationIgnored internal private(set) var isPulling = false

    @ObservationIgnored private weak var stage: LibraryDrawerStageNSView?
    @ObservationIgnored private var position: CGFloat = 0
    @ObservationIgnored private var isOpenTarget = false
    @ObservationIgnored private var motion: SidebarSwipeMotion?
    @ObservationIgnored private var generation = 0

    public init() {}

    /// 今見えている開き具合。途中で触れ直した時は、ここから動かす。
    internal var openness: CGFloat {
        guard let motion else { return position }
        return min(1, max(0, (isOpenTarget ? 1 : 0) + motion.offset(at: CACurrentMediaTime())))
    }

    internal func attach(_ stage: LibraryDrawerStageNSView) {
        // 表示の切り替えで載せ直されただけなら、動きをやり直さない。
        guard self.stage !== stage else { return }
        self.stage = stage
        if isPulling {
            stage.prepareToShow()
            stage.hold(openness: position)
        } else if isOpenTarget, position < 1 {
            settle(open: true)
        } else if isOpenTarget {
            stage.prepareToShow()
            stage.rest(open: true)
        }
    }

    internal func detach(_ stage: LibraryDrawerStageNSView) {
        guard self.stage === stage else { return }
        self.stage = nil
        position = openness.rounded()
        motion = nil
    }

    /// 閉じた状態から指で引き出す。
    internal func pull(to newOpenness: CGFloat) {
        if !isPulling {
            isPulling = true
            stage?.prepareToShow()
        }
        follow(to: newOpenness)
    }

    /// 開いたパネルを指で動かす。
    internal func follow(to newOpenness: CGFloat) {
        generation += 1
        motion = nil
        position = min(1, max(0, newOpenness))
        if !isActive { isActive = true }
        withoutImplicitActions { self.stage?.hold(openness: self.position) }
    }

    /// 画面の表示状態が変わった時に呼ぶ。指の操作で先に動き始めていれば何もしない。
    internal func presentationChanged(to isPresented: Bool) {
        guard isPresented != isOpenTarget || isPulling else { return }
        settle(open: isPresented)
    }

    /// 開くか閉じるかを決めて動かす。中身の更新より先に呼ぶ。
    /// - Parameter velocity: 離した時の速さ（移動距離/秒、開く向きが正）。
    internal func settle(
        open: Bool, velocity: CGFloat = 0, response: TimeInterval = LibraryDrawerAnimation.response
    ) {
        let current = openness
        let wasPulling = isPulling
        generation += 1
        isPulling = false
        isOpenTarget = open
        position = current
        motion = nil
        guard open || isActive else { return }
        if !isActive { isActive = true }
        guard let stage, stage.window != nil else {
            // 開く時は、土台が画面に載ってから動かす。
            if !open { rest() }
            return
        }
        if open, !wasPulling { stage.prepareToShow() }
        let start = current - (open ? 1 : 0)
        guard abs(start) > 0.001, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return rest() }
        let motion = SidebarSwipeMotion(start: start, velocity: velocity, response: response)
        self.motion = motion
        withoutImplicitActions { stage.slide(open: open, motion: motion) }
        // この後の更新を待たずに、描画側で動き始めさせる。
        CATransaction.flush()
        let expected = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration + 0.02) { [weak self] in
            guard let self, self.generation == expected else { return }
            self.rest()
        }
    }

    private func rest() {
        motion = nil
        position = isOpenTarget ? 1 : 0
        withoutImplicitActions { self.stage?.rest(open: self.isOpenTarget) }
        if isActive != isOpenTarget { isActive = isOpenTarget }
    }

    private func withoutImplicitActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

/// パネルが重なる間、下のサイドバーの操作を止める観測分離ラッパー。サイドバーは動かさない (#172)。
internal struct SidebarDrawerSwapWrapper<Content: View>: View {
    let store: BrowserStore
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .allowsHitTesting(!store.isHistoryDrawerPresented)
    }
}

internal struct LibraryDrawerOverlayView: View {
    @State private var preparationDelayElapsed = false
    @State private var historyPanelMounted = false
    let store: BrowserStore
    let gestureState: LibraryDrawerGestureState

    var body: some View {
        let isPresented = store.isHistoryDrawerPresented
        // 閉じ終わるまで同じパネルを残し、検索・選択状態ごと破棄する。
        let isActive = isPresented || gestureState.isActive
        let source = isActive ? nil : store.history.preparationSource
        let prepared = historyPanelMounted && source != nil && store.history.timelineCaches[.history]?.key == source

        ZStack {
            if isActive || prepared {
                LibraryDrawerStage(store: store, drawer: gestureState, isPrepared: prepared)
                    .ignoresSafeArea()
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
            }
        }
        .onAppear {
            store.onHistoryDrawerPresentedChange = { [weak gestureState] in gestureState?.presentationChanged(to: $0) }
        }
        .onChange(of: isPresented, initial: true) { _, isPresented in
            gestureState.presentationChanged(to: isPresented)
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
