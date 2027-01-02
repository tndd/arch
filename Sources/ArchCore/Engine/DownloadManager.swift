import AppKit
import Foundation
@preconcurrency import WebKit

public enum DownloadStatus: Equatable, Sendable {
    case downloading
    case completed
    case failed(String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .downloading: return false
        case .completed, .failed, .cancelled: return true
        }
    }
}

/// 予約中の更新がある間、次の更新を受け付けない。
internal final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isPending = false

    func enter() -> Bool {
        lock.withLock {
            guard !isPending else { return false }
            isPending = true
            return true
        }
    }

    func leave() {
        lock.withLock { isPending = false }
    }
}

public struct DownloadItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var filename: String
    public var sourceURL: URL?
    public var destinationURL: URL?
    public var totalBytes: Int64
    public var receivedBytes: Int64
    public var fractionCompleted: Double
    public var status: DownloadStatus
    public var startedAt: Date
    public var finishedAt: Date?
    public var canRetry: Bool

    public init(
        id: UUID = UUID(),
        filename: String,
        sourceURL: URL? = nil,
        destinationURL: URL? = nil,
        totalBytes: Int64 = -1,
        receivedBytes: Int64 = 0,
        fractionCompleted: Double = 0,
        status: DownloadStatus = .downloading,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        canRetry: Bool = false
    ) {
        self.id = id
        self.filename = filename
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.totalBytes = totalBytes
        self.receivedBytes = receivedBytes
        self.fractionCompleted = fractionCompleted
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.canRetry = canRetry
    }
}

/// Manages `WKDownload` lifecycle, deduplicated file saving into `~/Downloads`,
/// progress KVO observation, cancellation, resume/retry, and Finder integration (#77).
@MainActor
public final class BrowserDownloadManager: NSObject, WKDownloadDelegate {
    public private(set) var items: [DownloadItem] = []
    public var downloadsDirectory: URL

    public var onItemsChanged: (([DownloadItem]) -> Void)?
    public var onDownloadCompleted: ((DownloadItem) -> Void)?
    public var onDownloadFailed: ((DownloadItem, String) -> Void)?

    private var activeDownloads: [UUID: WKDownload] = [:]
    private var downloadIDsByObject: [ObjectIdentifier: UUID] = [:]
    private var progressObservations: [UUID: [NSKeyValueObservation]] = [:]
    private var resumeDataByID: [UUID: Data] = [:]

    public init(downloadsDirectory: URL? = nil) {
        self.downloadsDirectory = downloadsDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        super.init()
    }

    // MARK: - Pure Routing & Filename Helpers

    /// Decides whether a `WKNavigationResponse` should be routed to `.download` instead of rendered inline (#77).
    public static func shouldDownloadNavigationResponse(
        canShowMIMEType: Bool,
        isForMainFrame: Bool,
        contentDisposition: String?,
        mimeType: String?
    ) -> Bool {
        // 種別だけを見る。`inline; filename="attachment.pdf"` のような名前に反応しないため。
        if let type = contentDisposition?.split(separator: ";", omittingEmptySubsequences: false).first,
           type.trimmingCharacters(in: .whitespaces).lowercased() == "attachment" {
            return true
        }
        guard isForMainFrame else {
            return false
        }
        if !canShowMIMEType {
            return true
        }
        if let mime = mimeType?.lowercased(),
           mime == "application/octet-stream" || mime == "application/x-apple-diskimage" {
            return true
        }
        return false
    }

    /// Resolves a collision-free destination URL in `directory` by appending ` (1)`, ` (2)`, etc.
    /// whenever a file with the same name already exists (#77).
    public static func uniqueDestinationURL(
        for suggestedFilename: String,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let sanitized = sanitizeFilename(suggestedFilename)
        let candidate = directory.appendingPathComponent(sanitized)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = sanitized as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? sanitized : nsName.deletingPathExtension

        var counter = 1
        while counter < 10_000 {
            let numberedName = ext.isEmpty
                ? "\(stem) (\(counter))"
                : "\(stem) (\(counter)).\(ext)"
            let nextURL = directory.appendingPathComponent(numberedName)
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            counter += 1
        }
        let fallbackName = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString.prefix(8))"
            : "\(stem)-\(UUID().uuidString.prefix(8)).\(ext)"
        return directory.appendingPathComponent(fallbackName)
    }

    internal static func sanitizeFilename(_ raw: String) -> String {
        let lastComponent = (raw as NSString).lastPathComponent
        let trimmed = lastComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "download"
        }
        return trimmed
    }

    // MARK: - Live WKDownload Attachment

    @discardableResult
    public func attach(
        _ download: WKDownload,
        suggestedURL: URL? = nil,
        replacingItemID: UUID? = nil
    ) -> UUID {
        let id = replacingItemID ?? UUID()
        let initialURL = suggestedURL ?? download.originalRequest?.url
        let initialName = Self.sanitizeFilename(initialURL?.lastPathComponent ?? "download")

        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].sourceURL = initialURL ?? items[idx].sourceURL
            items[idx].status = .downloading
            items[idx].receivedBytes = 0
            items[idx].fractionCompleted = 0
            items[idx].finishedAt = nil
            items[idx].canRetry = false
        } else {
            let item = DownloadItem(
                id: id,
                filename: initialName,
                sourceURL: initialURL,
                status: .downloading,
                startedAt: Date(),
                canRetry: initialURL != nil
            )
            items.insert(item, at: 0)
        }

        activeDownloads[id] = download
        downloadIDsByObject[ObjectIdentifier(download)] = id
        download.delegate = self
        observeProgress(for: download, itemID: id)
        notifyChanged()
        return id
    }

    private func observeProgress(for download: WKDownload, itemID: UUID) {
        progressObservations[itemID]?.forEach { $0.invalidate() }
        let progress = download.progress
        let gate = ProgressGate()
        let observation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] prog, _ in
            // 受信のたびに届くので、画面へは 0.1 秒に 1 回だけ伝える。
            guard gate.enter() else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                gate.leave()
                self?.updateProgress(
                    id: itemID,
                    receivedBytes: prog.completedUnitCount,
                    totalBytes: prog.totalUnitCount,
                    fractionCompleted: prog.fractionCompleted
                )
            }
        }
        progressObservations[itemID] = [observation]
    }

    // MARK: - State Transitions (Also Directly Testable)

    @discardableResult
    public func registerDownload(
        id: UUID = UUID(),
        filename: String,
        sourceURL: URL?,
        destinationURL: URL? = nil,
        totalBytes: Int64 = -1
    ) -> DownloadItem {
        let item = DownloadItem(
            id: id,
            filename: Self.sanitizeFilename(filename),
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            totalBytes: totalBytes,
            status: .downloading,
            startedAt: Date(),
            canRetry: sourceURL != nil
        )
        items.insert(item, at: 0)
        notifyChanged()
        return item
    }

    public func updateProgress(
        id: UUID,
        receivedBytes: Int64,
        totalBytes: Int64,
        fractionCompleted: Double
    ) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].status == .downloading else {
            return
        }
        items[idx].receivedBytes = max(0, receivedBytes)
        items[idx].totalBytes = totalBytes
        let clamped: Double
        if totalBytes > 0 {
            clamped = min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
        } else {
            clamped = min(1.0, max(0.0, fractionCompleted))
        }
        items[idx].fractionCompleted = clamped
        notifyChanged()
    }

    public func markCompleted(id: UUID, destinationURL: URL? = nil) {
        cleanupLiveDownload(id: id)
        resumeDataByID.removeValue(forKey: id)
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let destinationURL {
            items[idx].destinationURL = destinationURL
            items[idx].filename = destinationURL.lastPathComponent
        }
        items[idx].fractionCompleted = 1.0
        if items[idx].totalBytes > 0 {
            items[idx].receivedBytes = items[idx].totalBytes
        }
        items[idx].status = .completed
        items[idx].finishedAt = Date()
        items[idx].canRetry = false
        let completed = items[idx]
        notifyChanged()
        onDownloadCompleted?(completed)
    }

    public func markFailed(id: UUID, message: String, resumeData: Data? = nil, isCancelled: Bool = false) {
        cleanupLiveDownload(id: id)
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let resumeData, !resumeData.isEmpty {
            resumeDataByID[id] = resumeData
        }
        items[idx].status = isCancelled ? .cancelled : .failed(message)
        items[idx].finishedAt = Date()
        items[idx].canRetry = (resumeDataByID[id] != nil) || (items[idx].sourceURL != nil)
        let failed = items[idx]
        notifyChanged()
        if !isCancelled {
            onDownloadFailed?(failed, message)
        }
    }

    // MARK: - User Actions

    public func cancelDownload(id: UUID) {
        if let download = activeDownloads[id] {
            cleanupLiveDownload(id: id)
            download.cancel { [weak self] resumeData in
                Task { @MainActor [weak self] in
                    self?.markFailed(id: id, message: "Cancelled", resumeData: resumeData, isCancelled: true)
                }
            }
        } else {
            markFailed(id: id, message: "Cancelled", resumeData: nil, isCancelled: true)
        }
    }

    public func retryDownload(id: UUID, using webView: WKWebView?) {
        guard let item = items.first(where: { $0.id == id }),
              item.status != .downloading else {
            return
        }
        guard let webView else { return }

        // 渡される WebView は休眠中の裏タブのこともある。起こしてから呼ぶ (#199)。
        if let resumeData = resumeDataByID.removeValue(forKey: id) {
            WebKitSPI.ensureResumed(webView) { [weak self, weak webView] in
                webView?.resumeDownload(fromResumeData: resumeData) { [weak self] download in
                    Task { @MainActor [weak self] in
                        self?.attach(download, suggestedURL: item.sourceURL, replacingItemID: id)
                    }
                }
            }
        } else if let sourceURL = item.sourceURL {
            WebKitSPI.ensureResumed(webView) { [weak self, weak webView] in
                webView?.startDownload(using: URLRequest(url: sourceURL)) { [weak self] download in
                    Task { @MainActor [weak self] in
                        self?.attach(download, suggestedURL: sourceURL, replacingItemID: id)
                    }
                }
            }
        }
    }

    public func removeItem(id: UUID) {
        if activeDownloads[id] != nil {
            cancelDownload(id: id)
        }
        resumeDataByID.removeValue(forKey: id)
        items.removeAll { $0.id == id }
        notifyChanged()
    }

    public func clearFinishedItems() {
        let removedIDs = items.filter { $0.status.isTerminal }.map(\.id)
        for id in removedIDs {
            resumeDataByID.removeValue(forKey: id)
        }
        items.removeAll { $0.status.isTerminal }
        notifyChanged()
    }

    public func revealInFinder(id: UUID) {
        guard let url = items.first(where: { $0.id == id })?.destinationURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openDownloadedFile(id: UUID) {
        guard let url = items.first(where: { $0.id == id })?.destinationURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func cleanupLiveDownload(id: UUID) {
        if let download = activeDownloads.removeValue(forKey: id) {
            downloadIDsByObject.removeValue(forKey: ObjectIdentifier(download))
        }
        progressObservations.removeValue(forKey: id)?.forEach { $0.invalidate() }
    }

    /// ネットから届いたファイルの印を付け、開くときに macOS の安全確認（Gatekeeper）を通す。
    internal static func quarantineIfNeeded(_ file: URL, source: URL?) {
        var file = file
        file.removeAllCachedResourceValues()
        if let known = try? file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
           !known.isEmpty { return }
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Arch",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String
        ]
        if let source, ManagedWebTab.isWebNavigationURL(source) {
            properties[kLSQuarantineDataURLKey as String] = source
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        try? file.setResourceValues(values)
    }

    private func notifyChanged() {
        onItemsChanged?(items)
    }

    // MARK: - WKDownloadDelegate

    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let destination = Self.uniqueDestinationURL(
            for: suggestedFilename,
            in: downloadsDirectory,
            fileManager: fm
        )
        if let id = downloadIDsByObject[ObjectIdentifier(download)],
           let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].filename = destination.lastPathComponent
            items[idx].destinationURL = destination
            if let responseURL = response.url {
                items[idx].sourceURL = responseURL
            }
            if response.expectedContentLength > 0 {
                items[idx].totalBytes = response.expectedContentLength
            }
            notifyChanged()
        }
        completionHandler(destination)
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let id = downloadIDsByObject[ObjectIdentifier(download)] else { return }
        if let item = items.first(where: { $0.id == id }), let file = item.destinationURL {
            Self.quarantineIfNeeded(file, source: item.sourceURL)
        }
        markCompleted(id: id)
    }

    public func download(
        _ download: WKDownload,
        didFailWithError error: Error,
        resumeData: Data?
    ) {
        guard let id = downloadIDsByObject[ObjectIdentifier(download)] else { return }
        let nsError = error as NSError
        let isCancelled = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
        markFailed(
            id: id,
            message: error.localizedDescription,
            resumeData: resumeData,
            isCancelled: isCancelled
        )
    }
}
