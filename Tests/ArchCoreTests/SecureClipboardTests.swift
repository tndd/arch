import AppKit
import Foundation
import Testing
import ArchCore

/// Serializes test suites that mutate the process-wide `NSPasteboard.general`
/// so parallel Swift Testing suites never wipe each other's clipboard contents (#63).
@MainActor
internal enum GeneralPasteboardTestLock {
    private static var isLocked = false
    private static var waiters: [CheckedContinuation<Void, Never>] = []

    static func withLock<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        while isLocked {
            await withCheckedContinuation { waiters.append($0) }
        }
        isLocked = true
        defer {
            isLocked = false
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.resume()
            }
        }
        return try await body()
    }

    static func snapshotItems(from pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    static func restoreItems(_ savedItems: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let objs = savedItems.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (t, d) in pairs { item.setData(d, forType: t) }
            return item
        }
        if !objs.isEmpty { pasteboard.writeObjects(objs) }
    }
}

// 旧 ArchCheck §15 からの移行。
// 対応表:
//   "SecureClipboard sets ConcealedType/TransientType pasteboard flags and key.fill SF Symbol exists" -> concealedAndTransientFlags()
@Suite("SecureClipboard", .serialized)
struct SecureClipboardTests {
    @MainActor
    @Test("SecureClipboard sets ConcealedType/TransientType pasteboard flags and key.fill SF Symbol exists")
    func concealedAndTransientFlags() async {
        await GeneralPasteboardTestLock.withLock {
            let pb = NSPasteboard.general
            let saved = GeneralPasteboardTestLock.snapshotItems(from: pb)
            defer { GeneralPasteboardTestLock.restoreItems(saved, to: pb) }

            SecureClipboard.copySecret("test-secret-xyz", clearAfterSeconds: 0)
            let types = pb.types ?? []
            let hasConcealed = types.contains(SecureClipboard.concealedType)
            let hasTransient = types.contains(SecureClipboard.transientType)
            let readBack = pb.string(forType: .string) == "test-secret-xyz"
            let keyIconExists = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil) != nil
            #expect(hasConcealed && hasTransient && readBack && keyIconExists)
        }
    }
}
