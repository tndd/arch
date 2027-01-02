import AppKit
import SwiftUI

extension Color {
    /// パネルの文字と薄い塗りの地色。暗いパネルでは白、明るいパネルでは墨色。
    static let drawerInk = dynamicDrawerColor(
        dark: .white, light: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1)
    )

    /// 一段沈める面の影。明るいパネルでは同じ濃さ指定でもずっと薄くする。
    static let drawerWell = dynamicDrawerColor(dark: .black, light: NSColor(white: 0, alpha: 0.22))

    /// 暗いパネル向けの鮮やかな色を、明るいパネルでも読める濃さにする。
    static func drawerAccent(_ color: RGBAColor) -> Color {
        dynamicDrawerColor(
            dark: NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha),
            light: NSColor(srgbRed: color.red * 0.55, green: color.green * 0.55, blue: color.blue * 0.55, alpha: color.alpha)
        )
    }

    private static func dynamicDrawerColor(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

/// Space-tinted surface palette shared by the Library drawer so the slide-out panel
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

    static func forSpace(_ space: Space, isDark: Bool) -> LibraryDrawerSurfacePalette {
        // サイドバーと同じスペース色をそのまま土台にする。別の色を混ぜると、どのスペースでも同じ色味に寄る。
        let primary = space.effectivePrimaryColor(isSystemDarkMode: isDark)
        let secondary = space.effectiveSecondaryColor(isSystemDarkMode: isDark)
        let accent = Color.drawerAccent(HistorySpaceBadge.vividAccent(for: space))

        func surface(_ c: RGBAColor, brightness: Double = 1) -> Color {
            Color(.sRGB, red: c.red * brightness, green: c.green * brightness, blue: c.blue * brightness, opacity: 0.985)
        }

        return LibraryDrawerSurfacePalette(
            backgroundTop: surface(secondary),
            backgroundBottom: surface(primary),
            railBackground: surface(primary, brightness: isDark ? 0.8 : 0.95),
            cardFill: Color.drawerInk.opacity(0.082),
            cardHoverFill: Color.drawerInk.opacity(0.125),
            cardSelectedFill: accent.opacity(0.20),
            searchBackground: Color.drawerWell.opacity(0.30),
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
        LibraryDrawerAnimation.width(of: displayedSection)
    }

    /// サイドバーと同じく、今のスペースの背景が暗いかで明暗を決める（#211）。
    internal var isDarkTheme: Bool {
        store.activeSpaceOutline.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
    }

    private var surfacePalette: LibraryDrawerSurfacePalette {
        LibraryDrawerSurfacePalette.forSpace(store.activeSpaceOutline, isDark: isDarkTheme)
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
                swipeOrigin: { [drawerGestureState] in (drawerGestureState?.openness ?? 1) - 1 },
                onInteractiveSwipe: { event in
                    handleDrawerDismissSwipe(event)
                }
            )
        )
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.drawerInk.opacity(0.11))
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
                    .frame(width: LibraryDrawerAnimation.shadowWidth)
                    .offset(x: LibraryDrawerAnimation.shadowWidth)
                    .allowsHitTesting(false)
                }
        }
        .environment(\.colorScheme, isDarkTheme ? .dark : .light)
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
                label: L10n.string("menu.spaces"),
                accentColor: surface.accentColor
            )

            railButton(
                section: .history,
                icon: "clock.arrow.circlepath",
                label: L10n.tr("履歴"),
                accentColor: surface.accentColor
            )

            railButton(
                section: .activity,
                icon: "waveform.path.ecg",
                label: L10n.tr("アクティビティ"),
                accentColor: surface.accentColor
            )

            Spacer()

            railButton(
                section: .downloads,
                icon: "arrow.down.circle",
                label: L10n.tr("ダウンロード"),
                badgeCount: store.activeDownloadCount,
                accentColor: surface.accentColor
            )

            HStack(spacing: 8) {
                Button {
                    closeDrawer()
                } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.tr("閉じる (Esc)"))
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
                        .foregroundStyle(isSelected ? accentColor : Color.drawerInk.opacity(0.62))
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
                    .foregroundStyle(isSelected ? Color.drawerInk : Color.drawerInk.opacity(0.72))
            }
            .frame(width: 68, height: 64)
            .background(
                isSelected ? Color.drawerInk.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    internal func closeDrawer() {
        store.isHistoryDrawerPresented = false
    }

    private func handleDrawerDismissSwipe(_ event: SidebarSpaceSwipeEvent) {
        guard let drawerGestureState else { return }
        switch event {
        case .changed(let progress):
            // 左スワイプ（progress < 0）だけを指に追従させる。
            if displayedSection == .history && progress < 0 {
                store.deferHistoryDrawerTitles()
            }
            drawerGestureState.follow(to: 1 + min(0, progress))

        case .ended(let targetOffset, let velocity):
            drawerGestureState.settle(
                open: targetOffset <= 0, velocity: velocity, response: LibraryDrawerAnimation.releaseResponse
            )
            if targetOffset > 0 {
                store.isHistoryDrawerPresented = false
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }

        case .cancelled:
            drawerGestureState.settle(open: true, response: LibraryDrawerAnimation.releaseResponse)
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ArcFolderIconView(isOpen: true, size: 17)
                Text(folder.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.92))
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
                        isDarkBackground: colorScheme == .dark
                    )
                    Text(tab.displayTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.drawerInk.opacity(0.9))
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
