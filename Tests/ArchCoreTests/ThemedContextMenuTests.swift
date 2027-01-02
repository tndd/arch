import CoreGraphics
import Testing
@testable import ArchCore

@Suite("ThemedContextMenu")
struct ThemedContextMenuTests {
    @Test("ストックとグリッドのアイコンは、解除の斜線を含めて同じ大きさ (#214)")
    func stockAndGridSymbolsShareOneSize() {
        let sizes = ArchSymbol.allCases.map { $0.image(pointSize: 13).size }
        #expect(sizes.allSatisfy { $0 == sizes[0] && $0.width == $0.height && $0.width <= 16 })
        #expect(ArchSymbol.allCases.allSatisfy { $0.image(pointSize: 13).isTemplate })
    }

    @Test("Clamped menu origin stays inside visible frame")
    func clampedMenuOriginStaysInsideVisibleFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let menuSize = CGSize(width: 240, height: 300)

        let normal = ThemedContextMenuPresenter.clampedMenuOrigin(
            anchor: CGPoint(x: 300, y: 600),
            size: menuSize,
            visibleFrame: visibleFrame,
            padding: 8
        )
        #expect(normal.x == 300)
        #expect(normal.y == 300)

        let clampedEdge = ThemedContextMenuPresenter.clampedMenuOrigin(
            anchor: CGPoint(x: 1180, y: 120),
            size: menuSize,
            visibleFrame: visibleFrame,
            padding: 8
        )
        #expect(clampedEdge.x == CGFloat(1200 - 240 - 8))
        #expect(clampedEdge.y == 8)
    }

    @Test("Submenu origin flips left when near right screen edge")
    func submenuOriginFlipsLeftWhenNearRightEdge() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let submenuSize = CGSize(width: 200, height: 180)

        let rightParent = CGRect(x: 100, y: 300, width: 230, height: 260)
        let rightRow = CGRect(x: 100, y: 500, width: 230, height: 28)
        let rightOrigin = ThemedContextMenuPresenter.submenuOrigin(
            parentFrame: rightParent,
            rowScreenRect: rightRow,
            submenuSize: submenuSize,
            visibleFrame: visibleFrame,
            padding: 8,
            overlap: 4
        )
        #expect(rightOrigin.x == rightParent.maxX - 4)

        let leftParent = CGRect(x: 940, y: 300, width: 230, height: 260)
        let leftRow = CGRect(x: 940, y: 500, width: 230, height: 28)
        let leftOrigin = ThemedContextMenuPresenter.submenuOrigin(
            parentFrame: leftParent,
            rowScreenRect: leftRow,
            submenuSize: submenuSize,
            visibleFrame: visibleFrame,
            padding: 8,
            overlap: 4
        )
        #expect(leftOrigin.x == leftParent.minX - submenuSize.width + 4)
    }

    @Test("Theme reflects dark and light modes")
    func themedContextMenuThemeReflectsDarkAndLightModes() {
        let darkTheme = ThemedContextMenuTheme(
            isDark: true,
            primaryColor: RGBAColor(red: 0.14, green: 0.22, blue: 0.45),
            secondaryColor: RGBAColor(red: 0.09, green: 0.11, blue: 0.25)
        )
        let lightTheme = ThemedContextMenuTheme(
            isDark: false,
            primaryColor: RGBAColor(red: 0.90, green: 0.92, blue: 0.98),
            secondaryColor: RGBAColor(red: 0.85, green: 0.88, blue: 0.95)
        )

        #expect(darkTheme.isDark)
        #expect(!lightTheme.isDark)
        #expect(darkTheme != lightTheme)
    }

    @Test("Folder palette order contains all 7 Finder colors ending with gray")
    func folderPaletteOrder() {
        let order = FolderAccentColor.paletteOrder
        #expect(order.count == 7)
        #expect(order.last == .gray)
    }
}

extension ThemedContextMenuTests {
    @MainActor @Test("ボタンの下に余白がなければ上へ、右端では右揃えで表示")
    func anchoredPlacement() {
        let screen = CGRect(x: -1000, y: 0, width: 1000, height: 700)
        let size = CGSize(width: 240, height: 280)
        let rect = CGRect(x: -80, y: 30, width: 50, height: 24)
        let point = ThemedContextMenuPresenter.menuAnchor(rect: rect, size: size, visibleFrame: screen)
        #expect(point.x == rect.maxX - size.width)
        #expect(point.y == rect.maxY + 4 + size.height)
        let top = rect.offsetBy(dx: -400, dy: 500)
        let other = ThemedContextMenuPresenter.menuAnchor(rect: top, size: size, visibleFrame: screen)
        #expect(other == CGPoint(x: top.minX, y: top.minY - 4))
    }
}
