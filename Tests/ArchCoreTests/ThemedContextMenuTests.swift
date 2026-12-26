import CoreGraphics
import Testing
@testable import ArchCore

@Suite("ThemedContextMenu")
struct ThemedContextMenuTests {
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

    @Test("Folder palette caret points at folder pill center and clamps inside rounded corners")
    func folderPaletteCaretCenterX() {
        // Folder pill centered inside palette
        let centered = FolderRenamePalettePresenter.caretCenterX(
            folderMidX: 80,
            paletteMinX: 16,
            paletteWidth: 200
        )
        #expect(centered == 64)

        // Folder pill near left edge -> clamped to inset
        let clampedLeft = FolderRenamePalettePresenter.caretCenterX(
            folderMidX: 10,
            paletteMinX: 16,
            paletteWidth: 200
        )
        #expect(clampedLeft == 16)

        // Folder pill near right edge -> clamped to width - inset
        let clampedRight = FolderRenamePalettePresenter.caretCenterX(
            folderMidX: 250,
            paletteMinX: 16,
            paletteWidth: 200
        )
        #expect(clampedRight == 184)

        // Disclosure triangle inside a top-level folder pill (window leading 8 + row 6 + triangle offset 14 = 28, palette minX = 8)
        let triangleX = FolderRenamePalettePresenter.caretCenterX(
            folderMidX: 14 + FolderRenamePalettePresenter.disclosureTriangleCenterOffset,
            paletteMinX: 8,
            paletteWidth: 224
        )
        #expect(triangleX == 20)
    }
}
