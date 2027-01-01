import AppKit
import SwiftUI

internal struct SpaceThemeBackdropView: View {
    let store: BrowserStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isBlurActive = !store.isFullScreen && activeSpace.isSidebarBlurEnabled
        let themeOpacity = max(0.0, min(1.0, activeSpace.sidebarThemeOpacity))
        let themeGradient = LinearGradient(
            colors: [
                activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        ZStack {
            // Keep NSVisualEffectView permanently mounted and toggle its active/hidden state
            // rather than destroying/recreating it across fullscreen transitions (#97).
            SidebarVibrancyBackdropView(
                material: activeSpace.sidebarBlurMaterial,
                isActive: isBlurActive
            )
            themeGradient
                .opacity(isBlurActive ? themeOpacity : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: store.activeSpaceID)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: activeSpace.themeColor)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            WindowDragRegionView()
                .frame(height: max(10, CGFloat(store.appearanceSettings.bezelThickness)))
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}

internal struct SidebarVibrancyBackdropView: NSViewRepresentable {
    let material: SidebarBlurMaterial
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var isActive: Bool = true

    private var appKitMaterial: NSVisualEffectView.Material {
        switch material {
        case .hudWindow: return .hudWindow
        case .popover: return .popover
        case .menu: return .menu
        case .underWindowBackground: return .underWindowBackground
        case .sidebar: return .sidebar
        case .headerView: return .headerView
        case .fullScreenUI: return .fullScreenUI
        }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = blendingMode
        view.state = isActive ? .followsWindowActiveState : .inactive
        view.material = appKitMaterial
        view.isEmphasized = false
        view.isHidden = !isActive
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != appKitMaterial {
            nsView.material = appKitMaterial
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
        let targetState: NSVisualEffectView.State = isActive ? .followsWindowActiveState : .inactive
        if nsView.state != targetState {
            nsView.state = targetState
        }
        if nsView.isHidden != !isActive {
            nsView.isHidden = !isActive
        }
        if nsView.isEmphasized {
            nsView.isEmphasized = false
        }
    }
}

internal struct FloatingSidebarOverlayView: View {
    let store: BrowserStore

    var body: some View {
        let isSystemDark = store.isSystemDarkMode
        let activeSpace = store.activeSpace
        let isDark = activeSpace.effectiveIsDark(isSystemDarkMode: isSystemDark)
        let themeGradient = LinearGradient(
            colors: [
                activeSpace.effectivePrimaryColor(isSystemDarkMode: isSystemDark).color,
                activeSpace.effectiveSecondaryColor(isSystemDarkMode: isSystemDark).color
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let floatingOpacity = max(0.76, min(1.0, activeSpace.sidebarThemeOpacity))

        HStack(spacing: 0) {
            SidebarView(store: store, isFloatingOverlay: true)
                .background(
                    ZStack {
                        if activeSpace.isSidebarBlurEnabled {
                            SidebarVibrancyBackdropView(
                                material: activeSpace.sidebarBlurMaterial,
                                blendingMode: .withinWindow
                            )
                            themeGradient.opacity(floatingOpacity)
                        } else {
                            themeGradient
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 18, x: 4, y: 6)
                .padding(.leading, 4)
                .padding(.vertical, 4)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
