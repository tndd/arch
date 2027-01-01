import AppKit
import SwiftUI

internal struct ToastOverlayView: View {
    let store: BrowserStore

    var body: some View {
        Group {
            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Text(toast)
                            .font(store.appearanceSettings.uiFont(size: 12.5, role: .emphasis))
                            .foregroundStyle(.white.opacity(0.95))

                        if let actionTitle = store.toastActionTitle {
                            Button(actionTitle) {
                                store.performToastAction()
                            }
                            .buttonStyle(.plain)
                            .font(store.appearanceSettings.uiFont(size: 12, role: .emphasis))
                            .foregroundStyle(Color(red: 0.56, green: 0.76, blue: 1.0))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Color(.sRGB, red: 0.11, green: 0.11, blue: 0.14, opacity: 0.96),
                        in: Capsule()
                    )
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                    .padding(.bottom, 22)
                }
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(store.toastActionTitle != nil)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: store.toastMessage)
    }
}
