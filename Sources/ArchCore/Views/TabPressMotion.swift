import AppKit

/// タブの行とタイルを押した時の沈み込み。配置には触れず、見えている面だけを縮める。
@MainActor
internal final class TabPressMotion {
    private static let key = "tabPress"
    private var layers: [(layer: CALayer, pressed: CATransform3D)] = []
    private var isDown = false

    func press(_ row: NSView) {
        guard !isDown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        isDown = true
        // 押した時の光が描かれてから、行ごと縮める。
        DispatchQueue.main.async { [weak self, weak row] in
            guard let self, let row, self.isDown else { return }
            self.sink(row)
        }
    }

    func release() {
        guard isDown else { return }
        isDown = false
        for (layer, pressed) in layers {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.stiffness = 815
            spring.damping = 32.5
            spring.fromValue = layer.presentation()?.transform ?? pressed
            spring.toValue = CATransform3DIdentity
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: Self.key)
        }
        layers = []
    }

    private func sink(_ row: NSView) {
        var page = row.superview
        while let view = page, !(view is SidebarPageHostingView) { page = view.superview }
        let isTile = page == nil
        guard let root = page ?? row.window?.contentView, let rootLayer = root.layer else { return }
        let rect = row.convert(row.bounds, to: root)
        let scale = CGSize(width: isTile ? 0.926 : 0.9815, height: 0.926)
        let center = root.convertToLayer(CGPoint(x: rect.midX, y: rect.midY))

        func visit(_ parent: CALayer) {
            for layer in parent.sublayers ?? [] where !layer.isHidden {
                if layer.delegate is SidebarDragCardNSView || layer.delegate is SidebarSpacePagerNSView { continue }
                let frame = root.convertFromLayer(layer.convert(layer.bounds, to: rootLayer))
                guard frame.isEmpty || frame.intersects(rect) else { continue }
                guard !frame.isEmpty, rect.insetBy(dx: -12, dy: -12).contains(frame) else { visit(layer); continue }
                let anchor = parent.convert(layer.position, to: rootLayer)
                let pressed = CATransform3DScale(CATransform3DMakeTranslation(
                    (scale.width - 1) * (anchor.x - center.x), (scale.height - 1) * (anchor.y - center.y), 0
                ), scale.width, scale.height, 1)
                let animation = CABasicAnimation(keyPath: "transform")
                animation.fromValue = layer.presentation()?.transform ?? CATransform3DIdentity
                animation.toValue = pressed
                animation.duration = 0.086
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
                layer.add(animation, forKey: Self.key)
                layers.append((layer, pressed))
            }
        }
        visit(rootLayer)
    }
}
