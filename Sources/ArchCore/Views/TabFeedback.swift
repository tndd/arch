import SwiftUI

/// AppKit のヒット領域は固定し、内側の表示だけを変形する。
@MainActor @Observable
final class TabFeedback {
    var contact: UnitPoint?
    private(set) var releaseCount = 0

    func end(click: Bool) {
        guard contact != nil else { return }
        contact = nil
        if click { releaseCount += 1 }
    }
}

/// LazyVGrid のセルごとに押下状態を独立させる。
struct TabFeedbackScope<Content: View>: View {
    @State private var feedback = TabFeedback()
    @ViewBuilder let content: (TabFeedback) -> Content

    var body: some View { content(feedback) }
}

struct TabFeedbackModifier: ViewModifier {
    let feedback: TabFeedback
    let pulseToken: Int
    let isPulseActive: Bool
    var tileTint: Color?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var waveStart: Date?
    @State private var lastToken = 0

    private var tile: Bool { tileTint != nil }
    private var tint: Color { tileTint ?? .accentColor }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: tile ? 10 : 8, style: .continuous)
    }

    func body(content: Content) -> some View {
        let pressed = feedback.contact != nil
        let sink = pressed && !reduceMotion
        content
            .overlay {
                if let point = feedback.contact {
                    shape.fill(RadialGradient(
                        colors: [.white.opacity(0.34), .clear], center: point,
                        startRadius: 0, endRadius: 36
                    ))
                    .overlay(shape.strokeBorder(tint.opacity(0.62), lineWidth: 1))
                    .overlay(shape.strokeBorder(tint.opacity(0.3), lineWidth: 3).blur(radius: 3))
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(x: sink ? (tile ? 0.926 : 0.9815) : 1, y: sink ? 0.926 : 1)
            .rotation3DEffect(.degrees(sink ? (Double(feedback.contact?.x ?? 0.5) - 0.5) * 9 : 0),
                              axis: (x: 0, y: 1, z: 0), perspective: 0.25)
            .offset(y: sink ? 1 : 0)
            .animation(reduceMotion ? nil : (pressed ? .easeOut(duration: 0.086)
                : .spring(response: 0.22, dampingFraction: 0.57)), value: pressed)
            .overlay {
                if let waveStart, !pressed {
                    TimelineView(.animation) { context in
                        let t = min(1, max(0, context.date.timeIntervalSince(waveStart) / 0.50))
                        ripple(t)
                    }
                    .allowsHitTesting(false)
                }
            }
            .task(id: waveStart) {
                guard waveStart != nil else { return }
                try? await Task.sleep(for: .milliseconds(510))
                if !Task.isCancelled { waveStart = nil }
            }
            .onChange(of: pressed) { _, down in
                if down { waveStart = nil }
            }
            .onChange(of: feedback.releaseCount) { _, _ in
                waveStart = Date()
            }
            .onChange(of: pulseToken, initial: true) { old, token in
                guard token > 0, token != lastToken else { return }
                lastToken = token
                // 押下中は解放時にまとめて再生し、状態変化だけでは押し込まない。
                if (old != token || isPulseActive), !pressed {
                    waveStart = Date()
                }
            }
            .onDisappear {
                feedback.end(click: false)
                waveStart = nil
            }
    }

    @ViewBuilder private func ripple(_ t: Double) -> some View {
        let fade = min(t / 0.12, (1 - t) / 0.88)
        let spread = reduceMotion ? 0 : (1 - pow(1 - t, 3)) * 8
        shape.inset(by: -spread)
            .stroke(tint, lineWidth: 1)
            .shadow(color: tint.opacity(0.45), radius: 2)
            .blur(radius: reduceMotion ? 0 : t * 1.2)
            .opacity(fade * 0.73)
        if !reduceMotion && t < 0.42 {
            let p = t / 0.42
            GeometryReader { proxy in
                LinearGradient(colors: [.clear, .white.opacity(0.42), .clear],
                               startPoint: UnitPoint(x: 0.26, y: 0), endPoint: UnitPoint(x: 0.74, y: 1))
                    .offset(x: proxy.size.width * (p - 0.5) * 1.7)
                    .opacity(1 - p)
            }
            .clipShape(shape)
        }
    }
}
