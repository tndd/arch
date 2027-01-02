import AppKit
import QuartzCore
@preconcurrency import WebKit

/// 「重く引いて、抜けたら一気に滑る」戻る / 進むの判定。
/// 移動量は macOS 標準のスワイプ追跡の値（1 で 1 ページ分、正が戻る向き）をそのまま使う。
internal struct SnapSwipeProgress {
    enum Step: Equatable {
        /// 引いている途中。`offset` は画面を動かすポイント数。
        case pull(CGFloat)
        case fire(SwipeNavigationDirection)
        case cancel
        case ignore
    }

    /// 通常のスワイプが指を離して切り替わるのと同じ移動量。
    static let threshold: CGFloat = 0.5
    private static let maxPull: CGFloat = 48

    let canGoBack: Bool
    let canGoForward: Bool
    private var isDone = false

    init(canGoBack: Bool, canGoForward: Bool) {
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
    }

    mutating func update(amount: CGFloat, phase: NSEvent.Phase) -> Step {
        guard !isDone else { return .ignore }
        let direction: SwipeNavigationDirection = amount > 0 ? .back : .forward
        let allowed = direction == .back ? canGoBack : canGoForward
        // `.ended` は標準の判定で「切り替える」。短く速く払った場合もここに来る。
        if allowed, amount != 0, abs(amount) >= Self.threshold || phase == .ended {
            isDone = true
            return .fire(direction)
        }
        if phase == .ended || phase == .cancelled {
            isDone = true
            return .cancel
        }
        let limit = allowed ? Self.maxPull : Self.maxPull / 2
        let pulled = limit * (1 - exp(-abs(amount) / (Self.threshold * 0.6)))
        return .pull(amount > 0 ? pulled : -pulled)
    }
}

/// 現在のページと移動先の画像を重ねて滑らせる面。クリックは下のページへ通す。
private final class SnapSwipeStageView: NSView {
    let under = CALayer()
    let top = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for page in [under, top] {
            page.frame = bounds
            page.contentsGravity = .resize
            layer?.addSublayer(page)
        }
        top.shadowOpacity = 0.28
        top.shadowRadius = 16
        top.shadowOffset = CGSize(width: -8, height: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 戻るときは現在のページが手前、進むときは次のページが右から手前に入る。
    /// `x` は引いた量（戻る向きが正）。
    func place(_ direction: SwipeNavigationDirection, x: CGFloat, duration: TimeInterval) {
        let width = bounds.width
        let topX = direction == .back ? max(0, x) : width + min(0, x)
        let shown = max(0, min(1, topX / max(1, width)))
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.12, 0.9, 0.18, 1))
        CATransaction.setDisableActions(duration == 0)
        top.position.x = width / 2 + topX
        under.position.x = width / 2 - (1 - shown) * width * 0.2
        CATransaction.commit()
    }
}

/// `ArchWebView` の横スワイプのうち、ページが使わなかったものを引き取る。
@MainActor
internal final class SnapSwipeController {
    private static let slideDuration: TimeInterval = 0.16

    weak var webView: ArchWebView?
    /// 設定で演出を切っている間は標準のスワイプを使う。
    var isWanted: () -> Bool = { false }
    var navigate: (SwipeNavigationDirection) -> Void = { _ in }

    /// ページが使わなかった横の操作で、次の移動から引き取る。
    private(set) var isArmed = false
    private(set) var isActive = false
    private var progress: SnapSwipeProgress?
    private var stage: SnapSwipeStageView?
    private var currentImage: CGImage?
    private var generation = 0
    private var isPinnedForTesting = false

    /// WebKit の標準の動きと切り替える。指が触れるたびに設定を確かめる。
    func refresh() {
        guard let webView, !isPinnedForTesting else { return }
        let wanted = isWanted()
            && NSEvent.isSwipeTrackingFromScrollEventsEnabled
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let active = WebKitSPI.setHorizontalRubberBanding(!wanted, on: webView) && wanted
        guard active != isActive else { return }
        isActive = active
        webView.allowsBackForwardNavigationGestures = !active
    }

    internal func activateForTesting() {
        isActive = true
        isPinnedForTesting = true
    }

    /// WebKit が「ページはこの操作を使わなかった」と知らせる。指の動き始めの 1 回だけ届き、
    /// スクロールの途中で端に着いた場合は届かない。
    func pageDidNotUse(_ event: NSEvent) {
        guard isActive, progress == nil, event.phase == .began,
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }
        isArmed = true
    }

    /// 引き取ったら `true`。その場合はページへ渡さない。
    func handle(_ event: NSEvent) -> Bool {
        if event.phase == .began || event.phase == .mayBegin {
            refresh()
            isArmed = false
        }
        if event.phase == .ended || event.phase == .cancelled { isArmed = false }
        guard isArmed, event.phase == .changed, let webView,
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
        isArmed = false
        let list = webView.backForwardList
        guard list.backItem != nil || list.forwardItem != nil else { return false }
        begin()
        let generation = generation
        event.trackSwipeEvent(
            options: .lockDirection,
            dampenAmountThresholdMin: list.forwardItem != nil ? -1 : 0,
            max: list.backItem != nil ? 1 : 0
        ) { [weak self] amount, phase, _, stop in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else {
                    stop.pointee = true
                    return
                }
                self.track(amount: amount, phase: phase)
            }
        }
        return true
    }

    func begin() {
        guard let webView else { return }
        finish()
        let list = webView.backForwardList
        progress = SnapSwipeProgress(canGoBack: list.backItem != nil, canGoForward: list.forwardItem != nil)
        let generation = generation
        let item = list.currentItem
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, 1200)))
        configuration.afterScreenUpdates = false
        WebKitSPI.performSafely("snapSwipeSnapshot") {
            webView.takeSnapshot(with: configuration) { [weak self] image, _ in
                var rect = CGRect(origin: .zero, size: image?.size ?? .zero)
                guard let self, self.generation == generation,
                      let cgImage = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
                self.currentImage = cgImage
                // 戻った直後の「進む」（またはその逆）で下に敷けるように残す。
                if let item { self.webView?.storeSnapshot?(cgImage, item) }
            }
        }
    }

    func track(amount: CGFloat, phase: NSEvent.Phase) {
        guard let step = progress?.update(amount: amount, phase: phase) else { return }
        switch step {
        case .pull(let offset):
            guard offset != 0 else { return }
            let direction: SwipeNavigationDirection = offset > 0 ? .back : .forward
            prepareStage(direction)?.place(direction, x: offset, duration: 0)
        case .fire(let direction):
            fire(direction)
        case .cancel:
            cancel()
        case .ignore:
            break
        }
    }

    /// 現在のページの画像が届くまでは何も重ねない。古い画像を重ねるとスクロール位置が飛んで見える。
    private func prepareStage(_ direction: SwipeNavigationDirection, requiresImage: Bool = true) -> SnapSwipeStageView? {
        guard let webView, !requiresImage || currentImage != nil else { return nil }
        let stage = stage ?? SnapSwipeStageView(frame: webView.bounds)
        if stage.superview == nil {
            stage.autoresizingMask = [.width, .height]
            webView.addSubview(stage)
            self.stage = stage
        }
        let list = webView.backForwardList
        let current = currentImage
            ?? list.currentItem.flatMap { webView.cachedSnapshot?($0) }
        let destination = webView.swipeSnapshotProvider?(direction)
        let fallback = (webView.underPageBackgroundColor ?? .windowBackgroundColor).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (page, image) in [
            (stage.top, direction == .back ? current : destination),
            (stage.under, direction == .back ? destination : current)
        ] {
            page.contents = image
            page.backgroundColor = image == nil ? fallback : nil
        }
        CATransaction.commit()
        return stage
    }

    private func fire(_ direction: SwipeNavigationDirection) {
        guard let webView, let stage = prepareStage(direction, requiresImage: false) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        stage.place(direction, x: direction == .back ? stage.bounds.width : -stage.bounds.width, duration: Self.slideDuration)
        let generation = generation
        let departed = webView.url
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.slideDuration))
            guard let self, self.generation == generation else { return }
            self.navigate(direction)
            // 移動先が描かれるまで画像を見せ続ける。読み込みが長ければ途中でも外す。
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(50))
                guard self.generation == generation else { return }
                if let webView = self.webView, webView.url != departed, !webView.isLoading { break }
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard self.generation == generation else { return }
            self.finish()
        }
    }

    private func cancel() {
        guard let stage else { return finish() }
        let direction: SwipeNavigationDirection = stage.top.position.x - stage.bounds.midX < stage.bounds.midX ? .back : .forward
        stage.place(direction, x: 0, duration: 0.18)
        let generation = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(190))
            guard self?.generation == generation else { return }
            self?.finish()
        }
    }

    /// 面を外して次の操作を受け付ける。タブを離れるときにも呼ぶ。
    func finish() {
        generation += 1
        progress = nil
        currentImage = nil
        isArmed = false
        stage?.removeFromSuperview()
        stage = nil
    }

    var isShowingPages: Bool { stage != nil }
    var hasPageImage: Bool { currentImage != nil }
}
