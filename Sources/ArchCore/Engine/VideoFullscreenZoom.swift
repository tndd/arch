import AppKit
import WebKit

/// YouTube のように文書全体を全画面化するプレイヤーでは WebKit の始点が
/// スクロール領域全体になり得る。表示中の映像を基準に同じ遷移の始点と復帰時の終点を補正する。
@MainActor
final class VideoFullscreenZoom {
    private var source: (rect: NSRect, time: ContinuousClock.Instant)?
    private var observer: CFRunLoopObserver?
    private var stateObservation: NSKeyValueObservation?
    private var returnRect: CGRect?

    func remember(_ measurement: VideoMeasurement, in web: WKWebView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let window = web.window, web.fullscreenState == .notInFullscreen,
              let crop = measurement.crop(in: web.bounds.size) else { return }
        let rect = window.convertToScreen(web.convert(crop, to: nil))
        source = (rect, .now)
    }

    func moved(_ web: WKWebView) {
        guard let source, source.time.duration(to: .now) < .seconds(2),
              web.window != nil else { return }
        self.source = nil
        stateObservation = web.observe(\.fullscreenState, options: [.new]) { [weak self] web, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch web.fullscreenState {
                case .exitingFullscreen:
                    if let rect = self.returnRect, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        self.watchAnimation(web, rect: rect, entering: false)
                    }
                case .notInFullscreen:
                    self.returnRect = nil
                    if let observer = self.observer { CFRunLoopObserverInvalidate(observer) }
                    self.stateObservation = nil
                default: break
                }
            }
        }
        watchAnimation(web, rect: source.rect, entering: true)
    }

    private func watchAnimation(_ web: WKWebView, rect: CGRect, entering: Bool) {
        // WebKit はウィンドウを移した後に遷移を構成する。Core Animation の
        // コミットより先に始点を合わせ、補正前のフレームが一瞬見えるのを防ぐ。
        if let observer { CFRunLoopObserverInvalidate(observer) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        let activity = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let token = CFRunLoopObserverCreateWithHandler(nil, activity, true, 0) { [weak self, weak web] token, _ in
            MainActor.assumeIsolated {
                guard let self, let web, .now < deadline, web.window != nil else {
                    CFRunLoopObserverInvalidate(token)
                    return
                }
                let state: WKWebView.FullscreenState = entering ? .enteringFullscreen : .exitingFullscreen
                if web.fullscreenState == state, Self.adjust(web, rect: rect, entering: entering) {
                    if entering { self.returnRect = rect }
                    CFRunLoopObserverInvalidate(token)
                }
            }
        }
        observer = token
        CFRunLoopAddObserver(CFRunLoopGetMain(), token, .commonModes)
    }

    private static func adjust(_ web: WKWebView, rect source: CGRect, entering: Bool) -> Bool {
        guard let window = web.window else { return false }
        var parent = web.superview
        while let view = parent {
            parent = view.superview
            // macOS の WebKit が生成した拡大遷移のみを対象にする。構造が変わったら標準動作に任せる。
            guard let layer = view.layer,
                  let zoom = layer.animation(forKey: "fullscreen")?.copy() as? CABasicAnimation,
                  zoom.keyPath == "transform",
                  entering ? (zoom.fromValue != nil && zoom.toValue == nil) : (zoom.fromValue == nil && zoom.toValue != nil),
                  let mask = layer.mask,
                  let group = mask.animation(forKey: "fullscreen")?.copy() as? CAAnimationGroup,
                  let animations = group.animations,
                  let bounds = animations.first(where: { ($0 as? CABasicAnimation)?.keyPath == "bounds" }) as? CABasicAnimation,
                  let position = animations.first(where: { ($0 as? CABasicAnimation)?.keyPath == "position" }) as? CABasicAnimation
            else { continue }
            if zoom.speed == 0, zoom.value(forKey: "archAdjusted") != nil { return false }
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            guard frame.width > 0, frame.height > 0 else { continue }
            let scale = max(source.width / frame.width, source.height / frame.height)
            guard scale > 0, scale < 1 else { return true }
            let anchor = CGPoint(x: layer.anchorPoint.x * frame.width, y: layer.anchorPoint.y * frame.height)
            let flipped = layer.superlayer?.isGeometryFlipped == true
            let midY = flipped ? frame.maxY - source.midY : source.midY - frame.minY
            let x = source.midX - frame.minX - anchor.x - (frame.width/2 - anchor.x) * scale
            let y = midY - anchor.y - (frame.height/2 - anchor.y) * scale
            var start = CATransform3DMakeScale(scale, scale, 1)
            start.m41 = x
            start.m42 = y
            zoom.setValue(true, forKey: "archAdjusted")
            let size = CGSize(width: source.width / scale, height: source.height / scale)
            let transform = NSValue(caTransform3D: start)
            let maskBounds = NSValue(rect: CGRect(origin: .zero, size: size))
            let maskPosition = NSValue(point: CGPoint(x: (frame.width-size.width)/2, y: (frame.height-size.height)/2))
            if entering {
                zoom.fromValue = transform
                bounds.fromValue = maskBounds
                position.fromValue = maskPosition
            } else {
                zoom.toValue = transform
                bounds.toValue = maskBounds
                position.toValue = maskPosition
            }
            // 準備中は速度0の仮アニメーション。その後に届く実際の遷移も同様に補正する。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.add(zoom, forKey: "fullscreen")
            mask.add(group, forKey: "fullscreen")
            CATransaction.commit()
            return zoom.speed > 0
        }
        return false
    }
}
