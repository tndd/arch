import AppKit
import SwiftUI

/// Space-tinted dark surface palette shared by the Library drawer so the slide-out panel
/// blends naturally with the active Space's theme color (#145).
internal struct LibraryDrawerSurfacePalette {
    let backgroundTop: Color
    let backgroundBottom: Color
    let railBackground: Color
    let cardFill: Color
    let cardHoverFill: Color
    let cardSelectedFill: Color
    let searchBackground: Color
    let accentColor: Color

    static func forSpace(_ space: Space) -> LibraryDrawerSurfacePalette {
        let primary = space.themeColor.darkPrimary
        let secondary = space.themeColor.darkSecondary
        let accent = HistorySpaceBadge.vividAccent(for: space).color

        func mixDark(_ c: RGBAColor, base: (Double, Double, Double), tintWeight: Double) -> Color {
            let r = base.0 * (1 - tintWeight) + c.red * tintWeight
            let g = base.1 * (1 - tintWeight) + c.green * tintWeight
            let b = base.2 * (1 - tintWeight) + c.blue * tintWeight
            return Color(.sRGB, red: min(1, max(0, r)), green: min(1, max(0, g)), blue: min(1, max(0, b)), opacity: 0.985)
        }

        let isAchromatic = space.themeColor == .gray
        let tintWeight = isAchromatic ? 0.14 : 0.34

        return LibraryDrawerSurfacePalette(
            backgroundTop: mixDark(secondary, base: (0.11, 0.12, 0.17), tintWeight: tintWeight),
            backgroundBottom: mixDark(primary, base: (0.085, 0.095, 0.14), tintWeight: tintWeight * 0.9),
            railBackground: mixDark(primary, base: (0.075, 0.082, 0.12), tintWeight: tintWeight * 0.78),
            cardFill: Color.white.opacity(isAchromatic ? 0.068 : 0.082),
            cardHoverFill: Color.white.opacity(0.125),
            cardSelectedFill: accent.opacity(0.20),
            searchBackground: Color.black.opacity(0.30),
            accentColor: accent
        )
    }
}

public struct LibraryDrawerView: View {
    @Bindable public var store: BrowserStore
    public var drawerGestureState: LibraryDrawerGestureState?
    @State internal var showArchivedSpaces: Bool = false
    @State private var isHistoryOrganizeMode: Bool = false
    @State private var historyKeyboardSelectedID: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var escapeMonitor = LibraryDrawerEscapeMonitor()

    public init(store: BrowserStore, drawerGestureState: LibraryDrawerGestureState? = nil) {
        self.store = store
        self.drawerGestureState = drawerGestureState
    }

    private var preparingHistory = false

    init(store: BrowserStore, drawerGestureState: LibraryDrawerGestureState, preparingHistory: Bool) {
        self.init(store: store, drawerGestureState: drawerGestureState)
        self.preparingHistory = preparingHistory
    }

    private var displayedSection: LibrarySection {
        preparingHistory ? .history : store.activeLibrarySection
    }

    private var drawerWidth: CGFloat {
        switch displayedSection {
        case .downloads: return 460
        case .spaces, .history, .activity: return 760
        }
    }

    private var surfacePalette: LibraryDrawerSurfacePalette {
        LibraryDrawerSurfacePalette.forSpace(store.activeSpace)
    }

    public var body: some View {
        let surface = surfacePalette

        ZStack(alignment: .leading) {
            LinearGradient(
                colors: [surface.backgroundTop, surface.backgroundBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(spacing: 0) {
                leftNavRail(surface: surface)

                Divider()
                    .opacity(0.22)

                Group {
                    switch displayedSection {
                    case .spaces:
                        spacesLibraryPanel
                    case .history:
                        HistoryTimelinePanelView(
                            store: store,
                            surface: surface,
                            isOrganizeMode: $isHistoryOrganizeMode,
                            keyboardSelectedID: $historyKeyboardSelectedID,
                            onClose: { closeDrawer() }
                        )
                    case .downloads:
                        downloadsLibraryPanel
                    case .activity:
                        ActivityDashboardPanelView(
                            store: store,
                            surface: surface,
                            onClose: { closeDrawer() }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: drawerWidth)
        .background(
            LibraryDrawerSwipeHostRepresentable(
                isSuspendedProvider: { [store] in
                    !store.isHistoryDrawerPresented
                        || store.isSpaceEditorPresented
                        || store.isCommandBarPresented
                },
                onInteractiveSwipe: { event in
                    handleDrawerDismissSwipe(event)
                }
            )
        )
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.white.opacity(0.11))
                .frame(width: 1)
                // オフスクリーン `.shadow(radius: 22)` を使わずにガウス減衰を再現する多段ストップ影 (#157)
                .overlay(alignment: .trailing) {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.36), location: 0.0),
                            .init(color: Color.black.opacity(0.20), location: 0.22),
                            .init(color: Color.black.opacity(0.08), location: 0.52),
                            .init(color: Color.black.opacity(0.02), location: 0.78),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 32)
                    .offset(x: 32)
                    .opacity(store.isHistoryDrawerPresented || drawerGestureState?.isInteractivePulling == true ? 1 : 0)
                    .allowsHitTesting(false)
                }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: store.isHistoryDrawerPresented, initial: true) { _, presented in
            if presented {
                escapeMonitor.start { handleEscapeKey() }
            } else {
                escapeMonitor.stop()
            }
        }
        .onDisappear {
            escapeMonitor.stop()
        }
        .onChange(of: store.activeLibrarySection) { _, newSection in
            if newSection != .history {
                isHistoryOrganizeMode = false
                historyKeyboardSelectedID = nil
            }
        }
    }

    private func handleEscapeKey() -> Bool {
        if ThemedContextMenuPresenter.shared.isPresented {
            return false
        }
        if store.isSpaceEditorPresented {
            return false
        }
        if store.activeLibrarySection == .history {
            if isHistoryOrganizeMode {
                isHistoryOrganizeMode = false
                return true
            }
            if historyKeyboardSelectedID != nil {
                historyKeyboardSelectedID = nil
                return true
            }
        }
        closeDrawer()
        return true
    }

    // MARK: - Left Navigation Rail

    private func leftNavRail(surface: LibraryDrawerSurfacePalette) -> some View {
        VStack(spacing: 10) {
            Spacer()
                .frame(height: 44)

            railButton(
                section: .spaces,
                icon: "rectangle.on.rectangle",
                label: "スペース",
                accentColor: surface.accentColor
            )

            railButton(
                section: .history,
                icon: "clock.arrow.circlepath",
                label: "履歴",
                accentColor: surface.accentColor
            )

            railButton(
                section: .activity,
                icon: "waveform.path.ecg",
                label: "アクティビティ",
                accentColor: surface.accentColor
            )

            Spacer()

            railButton(
                section: .downloads,
                icon: "arrow.down.circle",
                label: "ダウンロード",
                badgeCount: store.activeDownloadCount,
                accentColor: surface.accentColor
            )

            HStack(spacing: 8) {
                Button {
                    closeDrawer()
                } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("閉じる (Esc)")
            }
            .padding(.bottom, 12)
        }
        .frame(width: 82)
        .background(surface.railBackground)
    }

    private func railButton(
        section: LibrarySection,
        icon: String,
        label: String,
        badgeCount: Int = 0,
        accentColor: Color
    ) -> some View {
        let isSelected = displayedSection == section

        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                store.activeLibrarySection = section
            }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(isSelected ? accentColor : Color.white.opacity(0.62))
                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                            .offset(x: 8, y: -4)
                    }
                }
                Text(label)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
            }
            .frame(width: 68, height: 64)
            .background(
                isSelected ? Color.white.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    internal func closeDrawer() {
        drawerGestureState?.interactiveDismissProgress = 0
        drawerGestureState?.interactivePullProgress = 0
        store.isHistoryDrawerPresented = false
    }

    private func handleDrawerDismissSwipe(_ event: SidebarSpaceSwipeEvent) {
        switch event {
        case .changed(let progress):
            // 左スワイプ（progress < 0）のみを指追従で反映する
            let dismissAmount = max(0, min(1, -progress))
            if displayedSection == .history && dismissAmount > 0 {
                store.deferHistoryDrawerTitles()
            }
            drawerGestureState?.interactiveDismissProgress = dismissAmount

        case .ended(let targetOffset):
            if targetOffset > 0 {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                let animation = LibraryDrawerAnimation.transition(for: displayedSection, opening: false)
                if displayedSection == .history { store.deferHistoryDrawerTitles() }
                withAnimation(reduceMotion ? nil : animation, completionCriteria: .removed) {
                    drawerGestureState?.interactiveDismissProgress = 1.0
                } completion: {
                    guard store.isHistoryDrawerPresented,
                          (drawerGestureState?.interactiveDismissProgress ?? 0) >= 0.99 else { return }
                    var noAnim = Transaction(animation: nil)
                    noAnim.disablesAnimations = true
                    withTransaction(noAnim) {
                        store.isHistoryDrawerPresented = false
                        drawerGestureState?.interactiveDismissProgress = 0
                    }
                }
            } else {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    drawerGestureState?.interactiveDismissProgress = 0
                }
            }

        case .cancelled:
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                drawerGestureState?.interactiveDismissProgress = 0
            }
        }
    }
}

/// Captures Escape reliably while the Library drawer is visible even when no text field
/// or list element holds keyboard focus, while preserving IME composition and modal sheets (#145).
@MainActor
private final class LibraryDrawerEscapeMonitor {
    nonisolated(unsafe) private var monitor: Any?

    func start(onEscape: @escaping @MainActor () -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control])
            guard modifiers.isEmpty else { return event }

            // Preserve attached modal sheets and active IME composition cancellation
            if let window = event.window {
                if window.attachedSheet != nil { return event }
                if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return event
                }
            }

            return onEscape() ? nil : event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

internal struct SpaceCardFolderTreeView: View {
    let store: BrowserStore
    let folder: TabFolder
    let space: Space
    let depth: Int
    let onSelectTab: (BrowserTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ArcFolderIconView(isOpen: true, size: 17)
                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(6 + depth * 14))
            .padding(.vertical, 4)

            ForEach(space.tabs(inFolder: folder.id)) { tab in
                HStack(spacing: 9) {
                    FaviconView(
                        host: URLResolver.host(for: tab.url),
                        iconURL: tab.faviconURL,
                        fallbackText: tab.displayTitle,
                        size: 15,
                        isDarkBackground: true
                    )
                    Text(tab.displayTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(6 + (depth + 1) * 14))
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .onTapGesture {
                    onSelectTab(tab)
                }
            }

            ForEach(space.childFolders(of: folder.id)) { sub in
                SpaceCardFolderTreeView(
                    store: store,
                    folder: sub,
                    space: space,
                    depth: depth + 1,
                    onSelectTab: onSelectTab
                )
            }
        }
    }
}
