import SwiftUI

// MARK: - Floating Drag Preview Overlay (Bidirectional Tab <-> Tile Morphing)

/// ドラッグ中のタブやフォルダのカード。
///
/// 手の動きで変わるのは位置だけなので、SwiftUI を通さずカードの面ごと動かす。
internal struct SidebarFloatingDragOverlay: NSViewRepresentable {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let palette: SidebarThemePalette

    func makeNSView(context: Context) -> SidebarDragCardNSView {
        let view = SidebarDragCardNSView(card: NSHostingView(rootView: AnyView(
            SidebarDragCard(store: store, dragSession: dragSession, palette: palette)
        )))
        dragSession.dragCard = view
        view.follow(dragSession.dragLocation)
        return view
    }

    func updateNSView(_ nsView: SidebarDragCardNSView, context: Context) {}
}

internal final class SidebarDragCardNSView: NSView {
    /// 幅いっぱいのカードと影が収まり、つかんだ位置のずれも含められる大きさ。
    private static let canvas = NSSize(width: 960, height: 280)
    private let card: NSHostingView<AnyView>

    fileprivate init(card: NSHostingView<AnyView>) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true
        card.sizingOptions = []
        card.safeAreaRegions = []
        card.frame = NSRect(origin: .zero, size: Self.canvas)
        addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// カードの中心を `location` に合わせる。
    func follow(_ location: CGPoint) {
        card.setFrameOrigin(NSPoint(
            x: location.x - Self.canvas.width / 2, y: location.y - Self.canvas.height / 2
        ))
    }
}

private struct SidebarDragCard: View {
    let store: BrowserStore
    let dragSession: SidebarDragSession
    let palette: SidebarThemePalette

    var body: some View {
        ZStack {
            if let tabVisual = dragSession.draggedTabVisual {
                FloatingDraggedTabCard(
                    store: store,
                    visual: tabVisual,
                    asTile: dragSession.isHoveringGrid,
                    grabOffset: dragSession.dragGrabOffset,
                    rowWidth: max(140, dragSession.rowWidth),
                    rowHeight: max(28, dragSession.rowHeight),
                    rowIconSize: dragSession.rowIconSize,
                    tileSize: dragSession.gridTileSize,
                    tileIconSize: dragSession.gridIconSize,
                    fontSize: dragSession.sidebarFontSize,
                    palette: palette
                )
            } else if let folderVisual = dragSession.draggedFolderVisual {
                FloatingDraggedFolderCard(
                    store: store,
                    visual: folderVisual,
                    grabOffset: dragSession.dragGrabOffset,
                    rowWidth: max(140, dragSession.rowWidth),
                    rowHeight: max(28, dragSession.rowHeight),
                    iconSize: dragSession.rowIconSize,
                    fontSize: dragSession.sidebarFontSize,
                    palette: palette
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FloatingDraggedTabCard: View {
    let store: BrowserStore
    let visual: DraggedTabVisual
    let asTile: Bool
    let grabOffset: CGPoint
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let rowIconSize: CGFloat
    let tileSize: CGSize
    let tileIconSize: CGFloat
    let fontSize: CGFloat
    let palette: SidebarThemePalette

    @State private var hasLifted: Bool = false

    private var tileAccent: Color {
        visual.cachedTileAccent ?? palette.primaryText.opacity(palette.isDarkTheme ? 0.52 : 0.36)
    }

    var body: some View {
        let targetTileWidth = max(48, tileSize.width)
        let targetTileHeight = max(38, tileSize.height)
        let cardWidth = asTile ? targetTileWidth : rowWidth
        let cardHeight = asTile ? targetTileHeight : rowHeight
        let cornerRadius: CGFloat = asTile ? 10 : 8
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        let baseIconSize = max(tileIconSize, rowIconSize)
        let iconScale = asTile
            ? (tileIconSize / max(1, baseIconSize))
            : (rowIconSize / max(1, baseIconSize))
        let rowIconLeading: CGFloat = 10
        let iconOffsetX: CGFloat = asTile
            ? (cardWidth - baseIconSize) / 2
            : rowIconLeading - (baseIconSize - rowIconSize) / 2

        // Keep exact grab point in the starting shape, and glide smoothly to center
        // when morphing into the opposite shape so the card always sits naturally under the pointer.
        let clampedTabOffset = CGPoint(
            x: min(max(grabOffset.x, -rowWidth * 0.46), rowWidth * 0.46),
            y: min(max(grabOffset.y, -rowHeight * 0.45), rowHeight * 0.45)
        )
        let clampedTileOffset = CGPoint(
            x: min(max(grabOffset.x, -targetTileWidth * 0.42), targetTileWidth * 0.42),
            y: min(max(grabOffset.y, -targetTileHeight * 0.42), targetTileHeight * 0.42)
        )
        let activeOffset: CGPoint = {
            if visual.startedAsTile {
                return asTile ? clampedTileOffset : .zero
            } else {
                return asTile ? .zero : clampedTabOffset
            }
        }()

        ZStack(alignment: .leading) {
            // Title text fades and scales cleanly inside the clipped morphing container.
            Text(visual.title)
                .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(palette.primaryText)
                .frame(maxWidth: max(20, rowWidth - (rowIconLeading + rowIconSize + 20)), alignment: .leading)
                .offset(x: rowIconLeading + rowIconSize + 8)
                .opacity(asTile ? 0.0 : 1.0)
                .scaleEffect(asTile ? 0.84 : 1.0, anchor: .leading)

            // Single persistent FaviconView glides from left edge to tile center while resizing.
            FaviconView(
                host: visual.host,
                iconURL: visual.iconURL,
                fallbackText: visual.title,
                size: baseIconSize,
                isDarkBackground: palette.isDarkTheme
            )
            .scaleEffect(iconScale)
            .offset(x: iconOffsetX)
        }
        .frame(width: cardWidth, height: cardHeight, alignment: .leading)
        .background {
            ZStack {
                shape.fill(
                    palette.isDarkTheme
                        ? Color(.sRGB, red: 0.17, green: 0.18, blue: 0.22, opacity: asTile ? 0.96 : 0.94)
                        : Color(.sRGB, red: 0.97, green: 0.97, blue: 0.99, opacity: 0.97)
                )
                shape.fill(tileAccent.opacity(asTile ? (palette.isDarkTheme ? 0.18 : 0.11) : 0.0))
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                asTile
                    ? tileAccent.opacity(palette.isDarkTheme ? 0.65 : 0.55)
                    : (palette.isDarkTheme ? Color.white.opacity(0.22) : Color.black.opacity(0.14)),
                lineWidth: asTile ? 1.25 : 0.9
            )
        }
        .overlay(alignment: asTile ? .topTrailing : .trailing) {
            if visual.count > 1 {
                Text("\(visual.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.isDarkTheme ? .black.opacity(0.88) : .white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(palette.primaryText.opacity(0.9), in: Capsule())
                    .padding(asTile ? 4 : 6)
            }
        }
        .scaleEffect(hasLifted ? 1.03 : 1.0)
        .shadow(
            color: .black.opacity(palette.isDarkTheme ? 0.46 : 0.22),
            radius: asTile ? 14 : 12,
            y: asTile ? 6 : 5
        )
        .offset(x: activeOffset.x, y: activeOffset.y)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: asTile)
        .animation(.spring(response: 0.20, dampingFraction: 0.78), value: hasLifted)
        .onAppear {
            hasLifted = true
        }
    }
}

private struct FloatingDraggedFolderCard: View {
    let store: BrowserStore
    let visual: DraggedFolderVisual
    let grabOffset: CGPoint
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let iconSize: CGFloat
    let fontSize: CGFloat
    let palette: SidebarThemePalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            ArcFolderIconView(isOpen: visual.isExpanded, size: max(18, iconSize + 4))
            Text(visual.name)
                .font(store.appearanceSettings.uiFont(size: fontSize, role: .emphasis))
                .lineLimit(1)
                .foregroundStyle(palette.primaryText)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .frame(width: rowWidth, height: rowHeight)
        .background {
            shape.fill(
                palette.isDarkTheme
                    ? Color(.sRGB, red: 0.17, green: 0.18, blue: 0.22, opacity: 0.94)
                    : Color(.sRGB, red: 0.97, green: 0.97, blue: 0.99, opacity: 0.96)
            )
        }
        .overlay {
            shape.strokeBorder(
                palette.isDarkTheme ? Color.white.opacity(0.22) : Color.black.opacity(0.14),
                lineWidth: 0.9
            )
        }
        .shadow(color: .black.opacity(palette.isDarkTheme ? 0.45 : 0.22), radius: 12, y: 5)
        .offset(x: grabOffset.x, y: grabOffset.y)
    }
}
