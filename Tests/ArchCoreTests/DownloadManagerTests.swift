import ArchCore
import Foundation
import Testing

@Suite("DownloadManager")
struct DownloadManagerTests {
    @MainActor
    @Test("Navigation response routing detects non-showable MIME types and Content-Disposition attachments (#77)")
    func navigationResponseDownloadRouting() {
        #expect(BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: false,
            isForMainFrame: true,
            contentDisposition: nil,
            mimeType: "application/zip"
        ))
        #expect(BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: true,
            isForMainFrame: true,
            contentDisposition: "attachment; filename=\"report.pdf\"",
            mimeType: "application/pdf"
        ))
        #expect(BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: true,
            isForMainFrame: false,
            contentDisposition: "Attachment; filename=archive.tar.gz",
            mimeType: "application/gzip"
        ))
        #expect(!BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: true,
            isForMainFrame: true,
            contentDisposition: "inline",
            mimeType: "text/html"
        ))
        #expect(!BrowserDownloadManager.shouldDownloadNavigationResponse(
            canShowMIMEType: false,
            isForMainFrame: false,
            contentDisposition: nil,
            mimeType: "application/zip"
        ))
    }

    @MainActor
    @Test("uniqueDestinationURL auto-numbers colliding filenames and sanitizes path separators (#77)")
    func uniqueFilenameDeduplication() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("arch-dl-dedup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let first = BrowserDownloadManager.uniqueDestinationURL(for: "report.pdf", in: dir, fileManager: fm)
        #expect(first.lastPathComponent == "report.pdf")
        try Data("v1".utf8).write(to: first)

        let second = BrowserDownloadManager.uniqueDestinationURL(for: "report.pdf", in: dir, fileManager: fm)
        #expect(second.lastPathComponent == "report (1).pdf")
        try Data("v2".utf8).write(to: second)

        let third = BrowserDownloadManager.uniqueDestinationURL(for: "report.pdf", in: dir, fileManager: fm)
        #expect(third.lastPathComponent == "report (2).pdf")

        // Extensionless file
        let noExt1 = BrowserDownloadManager.uniqueDestinationURL(for: "README", in: dir, fileManager: fm)
        #expect(noExt1.lastPathComponent == "README")
        try Data("a".utf8).write(to: noExt1)
        let noExt2 = BrowserDownloadManager.uniqueDestinationURL(for: "README", in: dir, fileManager: fm)
        #expect(noExt2.lastPathComponent == "README (1)")

        // Path traversal / empty sanitization
        let sanitized = BrowserDownloadManager.uniqueDestinationURL(for: "../../evil:name.zip", in: dir, fileManager: fm)
        #expect(sanitized.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(!sanitized.lastPathComponent.contains("/"))
        #expect(!sanitized.lastPathComponent.contains(":"))

        let blank = BrowserDownloadManager.uniqueDestinationURL(for: "   ", in: dir, fileManager: fm)
        #expect(blank.lastPathComponent == "download")
    }

    @MainActor
    @Test("Download state transitions track progress, completion toast action, failure, cancellation, and clearing (#77)")
    func downloadStateTransitions() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-dl-state-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let url = URL(string: "https://example.com/files/arch.dmg")!
        let dest = tempDir.appendingPathComponent("arch.dmg")

        let item = store.downloadManager.registerDownload(
            filename: "arch.dmg",
            sourceURL: url,
            destinationURL: dest,
            totalBytes: 1000
        )
        #expect(store.downloads.count == 1)
        #expect(store.activeDownloadCount == 1)

        store.downloadManager.updateProgress(id: item.id, receivedBytes: 500, totalBytes: 1000, fractionCompleted: 0.5)
        #expect(store.downloads.first?.receivedBytes == 500)
        #expect(abs((store.downloads.first?.fractionCompleted ?? 0) - 0.5) < 0.001)

        store.downloadManager.markCompleted(id: item.id, destinationURL: dest)
        #expect(store.activeDownloadCount == 0)
        #expect(store.downloads.first?.status == .completed)
        #expect(store.downloads.first?.fractionCompleted == 1.0)
        #expect(store.toastMessage?.contains("arch.dmg") == true)
        #expect(store.toastActionTitle != nil)

        // Failure & cancellation
        let item2 = store.downloadManager.registerDownload(filename: "broken.zip", sourceURL: url, totalBytes: 200)
        store.downloadManager.markFailed(id: item2.id, message: "Network lost")
        #expect(store.downloads.first(where: { $0.id == item2.id })?.status == .failed("Network lost"))
        #expect(store.downloads.first(where: { $0.id == item2.id })?.canRetry == true)

        let item3 = store.downloadManager.registerDownload(filename: "cancel.zip", sourceURL: url, totalBytes: 200)
        store.cancelDownload(id: item3.id)
        #expect(store.downloads.first(where: { $0.id == item3.id })?.status == .cancelled)

        // Active item survives clearCompletedDownloads
        let activeItem = store.downloadManager.registerDownload(filename: "active.zip", sourceURL: url, totalBytes: 200)
        store.clearCompletedDownloads()
        #expect(store.downloads.map(\.id) == [activeItem.id])
    }
}
