import AppKit
import Foundation

/// Works around macOS `WKWebView`'s in-memory image paste bug (#6):
/// When an image is copied without a backing file URL (e.g. macOS screenshot to clipboard),
/// WebKit exposes a `FileSystemFileEntry` via `DataTransferItem.webkitGetAsEntry()` whose
/// `entry.file(...)` fails with `NotFoundError: Path does not exist`, stalling uploaders like
/// GitHub at `<!-- Uploading "image.png"... -->`.
///
/// Right before `WKWebView` handles a paste, if the pasteboard holds raw image data only (no
/// text and no existing file URL), this helper stages a temporary `image.png` file URL onto
/// the pasteboard and restores the original pasteboard contents once WebKit has read it.
@MainActor
public enum ClipboardImagePasteStager {
    public struct SavedItem: Sendable {
        public let payloads: [(rawType: String, data: Data)]
    }

    public struct StagedPasteRestore: Sendable {
        public let stagedChangeCount: Int
        public let fileURL: URL
        public let savedItems: [SavedItem]
    }

    private static let fileTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL,
        NSPasteboard.PasteboardType("public.file-url"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType")
    ]

    private static let richTextTypes: Set<NSPasteboard.PasteboardType> = [
        .rtf,
        .rtfd
    ]

    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")

    public static func defaultStagingRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-paste-images", isDirectory: true)
    }

    /// Returns true when an HTML pasteboard payload is purely an image wrapper
    /// (e.g. browser "Copy Image" writing `<meta charset='utf-8'><img src="...">`)
    /// with no visible text content that staging would discard.
    public static func isImageOnlyHTML(_ html: String) -> Bool {
        let lower = html.lowercased()
        guard lower.contains("<img") else { return false }
        var stripped = html
        let stripPatterns = [
            "<!--[\\s\\S]*?-->",
            "<script[\\s\\S]*?</script>",
            "<style[\\s\\S]*?</style>",
            "<title[\\s\\S]*?</title>",
            "<[^>]+>"
        ]
        for pattern in stripPatterns {
            stripped = stripped.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        stripped = stripped.replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True when the pasteboard contains image data (PNG/TIFF/JPEG) without existing file URLs,
    /// rich text, non-empty plain text, or text-bearing HTML (so browser "Copy Image" and macOS
    /// screenshots are staged cleanly while text/rich-text copies are untouched).
    public static func shouldStageImageFile(on pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types, !types.isEmpty else { return false }
        let typeSet = Set(types)
        if !typeSet.isDisjoint(with: fileTypes) || !typeSet.isDisjoint(with: richTextTypes) {
            return false
        }
        guard typeSet.contains(.png) || typeSet.contains(.tiff) || typeSet.contains(jpegType) else {
            return false
        }
        if typeSet.contains(.string),
           let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if typeSet.contains(.html),
           let html = pasteboard.string(forType: .html),
           !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !isImageOnlyHTML(html) {
            return false
        }
        return true
    }

    /// Extracts PNG bytes directly when present, or converts raw TIFF/JPEG clipboard data to PNG.
    public static func extractPNGData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff),
           !tiff.isEmpty,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           !png.isEmpty {
            return png
        }
        if let jpeg = pasteboard.data(forType: jpegType),
           !jpeg.isEmpty,
           let rep = NSBitmapImageRep(data: jpeg),
           let png = rep.representation(using: .png, properties: [:]),
           !png.isEmpty {
            return png
        }
        return nil
    }

    /// Stages a temporary `image.png` onto `pasteboard` when it contains raw image bytes only.
    public static func stageImageFileIfNeeded(
        on pasteboard: NSPasteboard = .general,
        stagingRoot: URL? = nil
    ) -> StagedPasteRestore? {
        guard shouldStageImageFile(on: pasteboard),
              let pngData = extractPNGData(from: pasteboard) else {
            return nil
        }

        let root = stagingRoot ?? defaultStagingRoot()
        pruneOldStagedFiles(in: root, maxAge: 600)

        let slotDir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = slotDir.appendingPathComponent("image.png")
        do {
            try FileManager.default.createDirectory(at: slotDir, withIntermediateDirectories: true)
            try pngData.write(to: fileURL, options: .atomic)
        } catch {
            return nil
        }

        // Snapshot original pasteboard items so we can restore them cleanly after WebKit reads the paste.
        var savedItems: [SavedItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var payloads: [(String, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    payloads.append((type.rawValue, data))
                }
            }
            if !payloads.isEmpty {
                savedItems.append(SavedItem(payloads: payloads))
            }
        }

        pasteboard.clearContents()
        pasteboard.writeObjects([fileURL as NSURL])
        let stagedChangeCount = pasteboard.changeCount

        return StagedPasteRestore(
            stagedChangeCount: stagedChangeCount,
            fileURL: fileURL,
            savedItems: savedItems
        )
    }

    /// Restores the original pasteboard contents ONLY if nothing else modified the pasteboard since staging.
    @discardableResult
    public static func restoreIfUnchanged(
        _ token: StagedPasteRestore,
        on pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard pasteboard.changeCount == token.stagedChangeCount else {
            return false
        }
        pasteboard.clearContents()
        let restoredItems: [NSPasteboardItem] = token.savedItems.map { saved in
            let item = NSPasteboardItem()
            for (rawType, data) in saved.payloads {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawType))
            }
            return item
        }
        if !restoredItems.isEmpty {
            pasteboard.writeObjects(restoredItems)
        }
        return true
    }

    private static func pruneOldStagedFiles(in root: URL, maxAge: TimeInterval) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for dir in children {
            let values = try? dir.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: dir)
            }
        }
    }
}
