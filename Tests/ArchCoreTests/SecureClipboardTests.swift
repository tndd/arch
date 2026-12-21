import AppKit
import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §15 からの移行。
// 対応表:
//   "SecureClipboard sets ConcealedType/TransientType pasteboard flags and key.fill SF Symbol exists" -> concealedAndTransientFlags()
@Suite("SecureClipboard", .serialized)
struct SecureClipboardTests {
    @MainActor
    @Test("SecureClipboard sets ConcealedType/TransientType pasteboard flags and key.fill SF Symbol exists")
    func concealedAndTransientFlags() {
        let pb = NSPasteboard.general
        let prev = pb.string(forType: .string)
        SecureClipboard.copySecret("test-secret-xyz", clearAfterSeconds: 0)
        let types = pb.types ?? []
        let hasConcealed = types.contains(SecureClipboard.concealedType)
        let hasTransient = types.contains(SecureClipboard.transientType)
        let readBack = pb.string(forType: .string) == "test-secret-xyz"
        pb.clearContents()
        if let prev { pb.setString(prev, forType: .string) }
        let keyIconExists = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil) != nil
        #expect(hasConcealed && hasTransient && readBack && keyIconExists)
    }
}
