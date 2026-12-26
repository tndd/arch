import AppKit
import SwiftUI

/// Caches rasterized Retina NSImages of ArcFolderIconView by `(isOpen, quantizedSize)` so
/// sidebar redraws never rebuild vector paths inside a SwiftUI Canvas.
@MainActor
public final class ArcFolderIconCache {
    public static let shared = ArcFolderIconCache()

    private struct Key: Hashable {
        let isOpen: Bool
        let sizeTenths: Int
    }

    private var cache: [Key: NSImage] = [:]

    private init() {}

    public var cachedCount: Int {
        cache.count
    }

    public func image(isOpen: Bool, size: CGFloat) -> NSImage {
        let key = Key(isOpen: isOpen, sizeTenths: Int((size * 10).rounded()))
        if let existing = cache[key] {
            return existing
        }
        let rendered = renderFolderIcon(isOpen: isOpen, size: size)
        cache[key] = rendered
        return rendered
    }

    private func renderFolderIcon(isOpen: Bool, size: CGFloat) -> NSImage {
        let scale: CGFloat = 2.0
        let pixelDim = max(16, Int((size * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelDim,
            height: pixelDim,
            bitsPerComponent: 8,
            bytesPerRow: pixelDim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        // Flip to top-left origin so vector geometry matches SwiftUI Canvas coordinates identically
        ctx.translateBy(x: 0, y: CGFloat(pixelDim))
        ctx.scaleBy(x: scale, y: -scale)

        let w = size
        let h = size
        let lineWidth = max(1.15, size * 0.085)
        let inset = lineWidth * 0.65

        let backTabColor = CGColor(srgbRed: 0.62, green: 0.69, blue: 0.98, alpha: 0.92)
        let white95 = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95)
        let white90 = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.90)
        let white88 = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.88)

        func fillVerticalBlueGradient(in path: CGPath, topY: CGFloat, bottomY: CGFloat, topRed: CGFloat, topGreen: CGFloat, bottomRed: CGFloat) {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let colors = [
                CGColor(srgbRed: topRed, green: topGreen, blue: 1.0, alpha: 1.0),
                CGColor(srgbRed: bottomRed, green: 0.22, blue: 0.96, alpha: 1.0)
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: w * 0.5, y: topY),
                    end: CGPoint(x: w * 0.5, y: bottomY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        if isOpen {
            let r = w * 0.12
            let tabW = w * 0.36
            let tabH = h * 0.16
            let topY = inset + h * 0.08
            let bottomY = h - inset - h * 0.06
            let leftX = inset + w * 0.02
            let rightX = w - inset - w * 0.12

            let back = CGMutablePath()
            back.move(to: CGPoint(x: leftX, y: topY + r))
            back.addQuadCurve(to: CGPoint(x: leftX + r, y: topY), control: CGPoint(x: leftX, y: topY))
            back.addLine(to: CGPoint(x: leftX + tabW - r * 0.5, y: topY))
            back.addLine(to: CGPoint(x: leftX + tabW + tabH * 0.65, y: topY + tabH))
            back.addLine(to: CGPoint(x: rightX - r, y: topY + tabH))
            back.addQuadCurve(to: CGPoint(x: rightX, y: topY + tabH + r), control: CGPoint(x: rightX, y: topY + tabH))
            back.addLine(to: CGPoint(x: rightX, y: bottomY - r))
            back.addQuadCurve(to: CGPoint(x: rightX - r, y: bottomY), control: CGPoint(x: rightX, y: bottomY))
            back.addLine(to: CGPoint(x: leftX + r, y: bottomY))
            back.addQuadCurve(to: CGPoint(x: leftX, y: bottomY - r), control: CGPoint(x: leftX, y: bottomY))
            back.closeSubpath()

            ctx.setFillColor(backTabColor)
            ctx.addPath(back)
            ctx.fillPath()

            ctx.setStrokeColor(white90)
            ctx.setLineWidth(lineWidth)
            ctx.addPath(back)
            ctx.strokePath()

            let flTopLeft = CGPoint(x: leftX + w * 0.14, y: topY + h * 0.24)
            let flTopRight = CGPoint(x: w - inset, y: topY + h * 0.24)
            let flBotRight = CGPoint(x: w - inset - w * 0.13, y: bottomY)
            let flBotLeft = CGPoint(x: leftX + w * 0.04, y: bottomY)

            let front = CGMutablePath()
            front.move(to: CGPoint(x: flTopLeft.x + r * 0.6, y: flTopLeft.y))
            front.addLine(to: CGPoint(x: flTopRight.x - r * 0.6, y: flTopRight.y))
            front.addQuadCurve(to: CGPoint(x: flTopRight.x - w * 0.02, y: flTopRight.y + r), control: flTopRight)
            front.addLine(to: CGPoint(x: flBotRight.x + w * 0.02, y: flBotRight.y - r * 0.6))
            front.addQuadCurve(to: CGPoint(x: flBotRight.x - r * 0.7, y: flBotRight.y), control: flBotRight)
            front.addLine(to: CGPoint(x: flBotLeft.x + r * 0.7, y: flBotLeft.y))
            front.addQuadCurve(to: CGPoint(x: flBotLeft.x + w * 0.01, y: flBotLeft.y - r * 0.7), control: flBotLeft)
            front.addLine(to: CGPoint(x: flTopLeft.x - w * 0.01, y: flTopLeft.y + r * 0.8))
            front.addQuadCurve(to: CGPoint(x: flTopLeft.x + r * 0.6, y: flTopLeft.y), control: flTopLeft)
            front.closeSubpath()

            fillVerticalBlueGradient(in: front, topY: flTopLeft.y, bottomY: bottomY, topRed: 0.20, topGreen: 0.32, bottomRed: 0.12)

            ctx.setStrokeColor(white95)
            ctx.setLineWidth(lineWidth)
            ctx.addPath(front)
            ctx.strokePath()
        } else {
            let r = w * 0.14
            let topY = inset + h * 0.09
            let bodyTopY = topY + h * 0.15
            let bottomY = h - inset - h * 0.07
            let leftX = inset + w * 0.03
            let rightX = w - inset - w * 0.03
            let tabEndX = leftX + w * 0.42

            let tabPath = CGMutablePath()
            tabPath.move(to: CGPoint(x: leftX, y: bodyTopY + r))
            tabPath.addLine(to: CGPoint(x: leftX, y: topY + r * 0.8))
            tabPath.addQuadCurve(to: CGPoint(x: leftX + r * 0.8, y: topY), control: CGPoint(x: leftX, y: topY))
            tabPath.addLine(to: CGPoint(x: tabEndX - r * 0.5, y: topY))
            tabPath.addLine(to: CGPoint(x: tabEndX + h * 0.12, y: bodyTopY))
            tabPath.addLine(to: CGPoint(x: rightX - r, y: bodyTopY))
            tabPath.addQuadCurve(to: CGPoint(x: rightX, y: bodyTopY + r), control: CGPoint(x: rightX, y: bodyTopY))
            tabPath.addLine(to: CGPoint(x: rightX, y: bottomY - r))
            tabPath.addQuadCurve(to: CGPoint(x: rightX - r, y: bottomY), control: CGPoint(x: rightX, y: bottomY))
            tabPath.addLine(to: CGPoint(x: leftX + r, y: bottomY))
            tabPath.addQuadCurve(to: CGPoint(x: leftX, y: bottomY - r), control: CGPoint(x: leftX, y: bottomY))
            tabPath.closeSubpath()

            ctx.setFillColor(backTabColor)
            ctx.addPath(tabPath)
            ctx.fillPath()

            let frontRect = CGRect(x: leftX, y: bodyTopY, width: rightX - leftX, height: bottomY - bodyTopY)
            let frontPath = CGPath(roundedRect: frontRect, cornerWidth: r, cornerHeight: r, transform: nil)
            fillVerticalBlueGradient(in: frontPath, topY: frontRect.minY, bottomY: frontRect.maxY, topRed: 0.21, topGreen: 0.34, bottomRed: 0.11)

            ctx.setStrokeColor(white95)
            ctx.setLineWidth(lineWidth)
            ctx.addPath(tabPath)
            ctx.strokePath()

            ctx.setStrokeColor(white88)
            ctx.setLineWidth(lineWidth * 0.85)
            ctx.move(to: CGPoint(x: leftX + lineWidth * 0.3, y: bodyTopY))
            ctx.addLine(to: CGPoint(x: rightX - lineWidth * 0.3, y: bodyTopY))
            ctx.strokePath()
        }

        guard let cg = ctx.makeImage() else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }
}

/// Caches tiny non-template colored swatch `NSImage`s for the folder color context menu (#98)
/// so macOS `NSMenu` renders true-color dots instead of monochrome template glyphs.
@MainActor
internal final class FolderColorSwatchCache {
    static let shared = FolderColorSwatchCache()

    private struct Key: Hashable {
        let color: FolderAccentColor
        let isDarkTheme: Bool
        let isSelected: Bool
    }

    private var cache: [Key: NSImage] = [:]

    private init() {}

    func image(for color: FolderAccentColor, isDarkTheme: Bool, isSelected: Bool) -> NSImage {
        let key = Key(color: color, isDarkTheme: isDarkTheme, isSelected: isSelected)
        if let existing = cache[key] {
            return existing
        }
        let size: CGFloat = 13
        let scale: CGFloat = 2
        let px = Int((size * scale).rounded())
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: px * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.scaleBy(x: scale, y: scale)

        let rgba = color.accentRGBA(isDarkTheme: isDarkTheme)
        let fillColor = CGColor(srgbRed: rgba.red, green: rgba.green, blue: rgba.blue, alpha: 1.0)
        let inset: CGFloat = 1.0
        let circleRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)

        ctx.setFillColor(fillColor)
        ctx.fillEllipse(in: circleRect)

        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: isDarkTheme ? 0.25 : 0.18))
        ctx.setLineWidth(0.75)
        ctx.strokeEllipse(in: circleRect)

        if isSelected {
            // Crisp white checkmark inside the swatch so the active color is unmistakable.
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.98))
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: 3.8, y: 6.4))
            ctx.addLine(to: CGPoint(x: 5.7, y: 4.4))
            ctx.addLine(to: CGPoint(x: 9.2, y: 8.4))
            ctx.strokePath()
        }

        guard let cg = ctx.makeImage() else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
        img.isTemplate = false
        cache[key] = img
        return img
    }
}

/// Custom vector folder icon matching Arc's vibrant cobalt-blue fill with crisp white outline,
/// backed by `ArcFolderIconCache` to avoid per-redraw SwiftUI Canvas work.
public struct ArcFolderIconView: View {
    public let isOpen: Bool
    public let size: CGFloat

    public init(isOpen: Bool, size: CGFloat = 16) {
        self.isOpen = isOpen
        self.size = size
    }

    public var body: some View {
        Image(nsImage: ArcFolderIconCache.shared.image(isOpen: isOpen, size: size))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// Native AppKit inline text field that focuses immediately and selects all text
/// (matching Arc's immediate inline folder/tab rename, with optional faint placeholder for #88).
public struct InlineRenameTextField: NSViewRepresentable {
    public let initialText: String
    public let placeholder: String?
    public let fontSize: CGFloat
    public let isDarkTheme: Bool
    public let commitOnEndEditing: Bool
    public let onTextChange: ((String) -> Void)?
    public let onCommit: (String) -> Void
    public let onCancel: () -> Void

    public init(
        initialText: String,
        placeholder: String? = nil,
        fontSize: CGFloat,
        isDarkTheme: Bool,
        commitOnEndEditing: Bool = true,
        onTextChange: ((String) -> Void)? = nil,
        onCommit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialText = initialText
        self.placeholder = placeholder
        self.fontSize = fontSize
        self.isDarkTheme = isDarkTheme
        self.commitOnEndEditing = commitOnEndEditing
        self.onTextChange = onTextChange
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            commitOnEndEditing: commitOnEndEditing,
            onTextChange: onTextChange,
            onCommit: onCommit,
            onCancel: onCancel
        )
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: initialText)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        field.textColor = isDarkTheme ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.9)
        field.lineBreakMode = .byTruncatingTail
        applyPlaceholder(to: field)
        field.delegate = context.coordinator

        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            if !field.stringValue.isEmpty {
                field.currentEditor()?.selectAll(nil)
            }
        }
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        nsView.font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        nsView.textColor = isDarkTheme ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.9)
        context.coordinator.commitOnEndEditing = commitOnEndEditing
        context.coordinator.onTextChange = onTextChange
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
        applyPlaceholder(to: nsView)
    }

    private func applyPlaceholder(to field: NSTextField) {
        guard let placeholder, !placeholder.isEmpty else {
            field.placeholderAttributedString = nil
            return
        }
        let color = isDarkTheme
            ? NSColor.white.withAlphaComponent(0.38)
            : NSColor.black.withAlphaComponent(0.34)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: color
            ]
        )
    }

    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var commitOnEndEditing: Bool
        var onTextChange: ((String) -> Void)?
        var onCommit: (String) -> Void
        var onCancel: () -> Void
        private var finished = false

        init(
            commitOnEndEditing: Bool,
            onTextChange: ((String) -> Void)?,
            onCommit: @escaping (String) -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.commitOnEndEditing = commitOnEndEditing
            self.onTextChange = onTextChange
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            onTextChange?(field.stringValue)
        }

        public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                finish(with: control.stringValue, cancelled: false)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                finish(with: control.stringValue, cancelled: true)
                return true
            }
            return false
        }

        public func controlTextDidEndEditing(_ obj: Notification) {
            guard commitOnEndEditing else { return }
            guard let field = obj.object as? NSTextField else { return }
            finish(with: field.stringValue, cancelled: false)
        }

        private func finish(with text: String, cancelled: Bool) {
            guard !finished else { return }
            finished = true
            if cancelled {
                onCancel()
            } else {
                onCommit(text)
            }
        }
    }
}

/// Inline color swatch row embedded inside the expanding folder rename card (#102).
/// Renders directly in the sidebar view tree so scrolling never lags and the card
/// visibly owns both the folder name and its accent color.
public struct FolderInlineColorPaletteRow: View {
    public let selectedColor: FolderAccentColor
    public let isDarkTheme: Bool
    public let dotSize: CGFloat
    public let onSelectColor: (FolderAccentColor) -> Void

    private static let displayOrder: [FolderAccentColor] = FolderAccentColor.paletteOrder

    public init(
        selectedColor: FolderAccentColor,
        isDarkTheme: Bool,
        dotSize: CGFloat = 16,
        onSelectColor: @escaping (FolderAccentColor) -> Void
    ) {
        self.selectedColor = selectedColor
        self.isDarkTheme = isDarkTheme
        self.dotSize = dotSize
        self.onSelectColor = onSelectColor
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.displayOrder.enumerated()), id: \.element.id) { index, option in
                let isSelected = option == selectedColor
                let fill = option.accentColor(isDarkTheme: isDarkTheme)

                Button {
                    onSelectColor(option)
                } label: {
                    ZStack {
                        if isSelected {
                            Circle()
                                .strokeBorder(
                                    Color.white.opacity(isDarkTheme ? 0.65 : 0.90),
                                    lineWidth: 1.5
                                )
                                .frame(width: dotSize + 4, height: dotSize + 4)
                        }
                        Circle()
                            .fill(fill)
                            .frame(width: dotSize, height: dotSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        Color.black.opacity(isDarkTheme ? 0.24 : 0.14),
                                        lineWidth: 0.5
                                    )
                            )
                            .overlay {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: max(8, dotSize * 0.52), weight: .bold))
                                        .foregroundStyle(Color.white)
                                }
                            }
                    }
                    .frame(width: dotSize + 4, height: dotSize + 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.localizedName)

                if index < Self.displayOrder.count - 1 {
                    Spacer(minLength: 2)
                }
            }
        }
    }
}

/// Invisible background monitor attached to the inline expanding folder edit card (#102).
/// Commits editing when the user clicks outside the card or the app/window loses focus,
/// using live window coordinates so it always tracks scrolling accurately.
internal struct FolderInlineEditOutsideClickMonitor: NSViewRepresentable {
    let onCommitOutside: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorNSView {
        let view = MonitorNSView()
        view.onCommitOutside = onCommitOutside
        return view
    }

    func updateNSView(_ nsView: MonitorNSView, context: Context) {
        nsView.onCommitOutside = onCommitOutside
    }

    static func dismantleNSView(_ nsView: MonitorNSView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class MonitorNSView: NSView {
        var onCommitOutside: (@MainActor () -> Void)?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                startMonitoring(window: window)
            } else {
                stopMonitoring()
            }
        }

        private func startMonitoring(window: NSWindow) {
            stopMonitoring()

            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self, let win = self.window else { return event }
                if event.window === win {
                    let cardRectInWindow = self.convert(self.bounds, to: nil)
                    if cardRectInWindow.insetBy(dx: -2, dy: -2).contains(event.locationInWindow) {
                        return event
                    }
                }
                let commit = self.onCommitOutside
                self.stopMonitoring()
                Task { @MainActor in
                    commit?()
                }
                return event
            }

            let appResign = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let commit = self.onCommitOutside
                    self.stopMonitoring()
                    commit?()
                }
            }
            let winResign = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let commit = self.onCommitOutside
                    self.stopMonitoring()
                    commit?()
                }
            }
            observers = [appResign, winResign]
        }

        nonisolated func stopMonitoring() {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }

        deinit {
            stopMonitoring()
        }
    }
}
