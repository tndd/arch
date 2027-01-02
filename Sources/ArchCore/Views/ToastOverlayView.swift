import AppKit
import SwiftUI

internal struct ToastOverlayView: View {
    let store: BrowserStore

    var body: some View {
        ToastStage(card: store.toastMessage.map { message in
            ToastCard(
                message: message, actionTitle: store.toastActionTitle,
                appearance: store.appearanceSettings, action: { [store] in store.performToastAction() }
            )
        })
    }
}

private struct ToastCard: View {
    let message: String
    let actionTitle: String?
    let appearance: AppearanceSettings
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(message)
                .font(appearance.uiFont(size: 12.5, role: .emphasis))
                .foregroundStyle(.white.opacity(0.95))

            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(appearance.uiFont(size: 12, role: .emphasis))
                    .foregroundStyle(Color(red: 0.56, green: 0.76, blue: 1.0))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.sRGB, red: 0.11, green: 0.11, blue: 0.14, opacity: 0.96), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        .padding(1)
    }
}

/// 通知の出し入れ。窓の配置に加わらず、カードの面だけを動かす。
private struct ToastStage: NSViewRepresentable {
    let card: ToastCard?

    func makeNSView(context: Context) -> ToastStageNSView { ToastStageNSView() }
    func updateNSView(_ nsView: ToastStageNSView, context: Context) { nsView.show(card) }
}

internal final class ToastStageNSView: NSView {
    private static let bottom: CGFloat = 21
    private static let travel: CGFloat = 36
    private var host: NSHostingView<ToastCard>?
    private var acceptsClicks = false

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard acceptsClicks, let host, let superview,
              host.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        place()
    }

    fileprivate func show(_ card: ToastCard?) {
        guard let card else { return hide() }
        acceptsClicks = card.actionTitle != nil
        if let host, host.layer?.animation(forKey: "out") == nil {
            host.rootView = card
            return place()
        }
        host?.removeFromSuperview()
        let made = NSHostingView(rootView: card)
        made.safeAreaRegions = []
        made.wantsLayer = true
        addSubview(made)
        host = made
        place()
        animate(made, appearing: true)
    }

    private func hide() {
        guard let host, host.layer?.animation(forKey: "out") == nil else { return }
        acceptsClicks = false
        animate(host, appearing: false)
    }

    private func place() {
        guard let host else { return }
        let size = host.fittingSize
        let frame = NSRect(
            x: ((bounds.width - size.width) / 2).rounded(), y: bounds.height - size.height - Self.bottom,
            width: size.width, height: size.height
        )
        if host.frame != frame { host.frame = frame }
    }

    private func animate(_ host: NSHostingView<ToastCard>, appearing: Bool) {
        guard let layer = host.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        let move = CABasicAnimation(keyPath: "transform.translation.y")
        let away = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0
            : (layer.superlayer?.contentsAreFlipped() == true ? Self.travel : -Self.travel)
        (fade.fromValue, fade.toValue) = appearing ? (0, 1) : (1, 0)
        (move.fromValue, move.toValue) = appearing ? (away, 0) : (0, away)
        let group = CAAnimationGroup()
        group.animations = [fade, move]
        group.duration = 0.18
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        if !appearing {
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            CATransaction.setCompletionBlock { [weak self, weak host] in
                host?.removeFromSuperview()
                if self?.host === host { self?.host = nil }
            }
        }
        layer.add(group, forKey: appearing ? "in" : "out")
        CATransaction.commit()
    }
}
