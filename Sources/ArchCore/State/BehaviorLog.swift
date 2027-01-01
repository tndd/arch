import Foundation
import Darwin

/// One line of the behavior log ("strong history"). Timestamps are recorded twice —
/// ISO 8601 with the local timezone offset for humans, and UNIX epoch seconds for
/// machine joins — so entries can be lined up against Facet's battery / sleep data
/// by time. Optional fields are omitted from the JSON when absent.
public struct BehaviorLogEvent: Codable, Equatable, Sendable {
    public var ts: String
    public var epoch: Double
    public var kind: String
    public var tab: String?
    public var space: String?
    public var url: String?
    public var title: String?
    public var detail: String?

    public init(
        ts: String,
        epoch: Double,
        kind: String,
        tab: String? = nil,
        space: String? = nil,
        url: String? = nil,
        title: String? = nil,
        detail: String? = nil
    ) {
        self.ts = ts
        self.epoch = epoch
        self.kind = kind
        self.tab = tab
        self.space = space
        self.url = url
        self.title = title
        self.detail = detail
    }
}

/// Append-only JSONL writer for the behavior log. One file per day
/// (`behavior-yyyy-MM-dd.jsonl`), files older than `retentionDays` are pruned when a
/// new day's file is opened. Writes happen only at the moment an event occurs —
/// there is no timer, queue, or background flush — so the log costs nothing while
/// nothing is happening. Local files only; nothing is ever sent anywhere.
///
/// Thread-safe via an internal lock so both `@MainActor` callers and the background
/// `MainThreadHangWatchdog` can flush diagnostics even while the main thread is stalled (#97).
public final class BehaviorLogger: @unchecked Sendable {
    public static let retentionDays = 14

    private let lock = NSLock()
    private let directory: URL
    private var fileHandle: FileHandle?
    private var openDayStamp = ""
    private let encoder: JSONEncoder
    private let isoFormatter: ISO8601DateFormatter
    private let dayStampFormatter: DateFormatter

    public init(directory: URL) {
        self.directory = directory
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        iso.timeZone = TimeZone.current
        self.isoFormatter = iso
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        self.dayStampFormatter = day
    }

    public func log(
        kind: String,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        url: String? = nil,
        title: String? = nil,
        detail: String? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let event = BehaviorLogEvent(
            ts: isoFormatter.string(from: now),
            epoch: now.timeIntervalSince1970,
            kind: kind,
            tab: tabID?.uuidString,
            space: spaceID?.uuidString,
            url: url,
            title: title,
            detail: detail
        )
        guard let data = try? encoder.encode(event) else { return }
        ensureOpenLocked(dayStamp: dayStampFormatter.string(from: now))
        guard let fileHandle else { return }
        var line = data
        line.append(0x0A)
        try? fileHandle.write(contentsOf: line)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    /// 消した履歴の URL と題名を記録からも除く。`urls` が nil なら全件。時刻と種別は診断用に残す。
    public func redactPages(urls: Set<String>?) {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        let decoder = JSONDecoder()
        for stamp in BehaviorLogReader.availableDayStamps(in: directory) {
            let file = BehaviorLogReader.fileURL(in: directory, dayStamp: stamp)
            guard let data = try? Data(contentsOf: file) else { continue }
            var output = Data(capacity: data.count)
            var changed = false
            for line in data.split(separator: 0x0A) {
                if var event = try? decoder.decode(BehaviorLogEvent.self, from: Data(line)),
                   event.url != nil || event.title != nil || event.detail?.contains("://") == true,
                   urls == nil || event.url.map({ urls!.contains($0) }) == true {
                    event.url = nil
                    event.title = nil
                    if event.detail?.contains("://") == true { event.detail = nil }
                    if let redacted = try? encoder.encode(event) {
                        output.append(redacted)
                        output.append(0x0A)
                        changed = true
                        continue
                    }
                }
                output.append(contentsOf: line)
                output.append(0x0A)
            }
            if changed {
                try? output.write(to: file, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }

    private func closeLocked() {
        if let fileHandle {
            try? fileHandle.close()
        }
        fileHandle = nil
        openDayStamp = ""
    }

    private func ensureOpenLocked(dayStamp: String) {
        if fileHandle != nil, openDayStamp == dayStamp { return }
        closeLocked()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneOldFilesLocked()
        let fileURL = directory.appendingPathComponent("behavior-\(dayStamp).jsonl")
        // 別ウィンドウ・別プロセスからの日次ログの追記位置を競合させない。
        let fd = Darwin.open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        fileHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        openDayStamp = dayStamp
    }

    private func pruneOldFilesLocked() {
        let cutoff = dayStampFormatter.string(
            from: Date().addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        )
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("behavior-") && name.hasSuffix(".jsonl") {
            let stamp = String(name.dropFirst("behavior-".count).dropLast(".jsonl".count))
            if stamp < cutoff {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}

/// Lightweight background main-thread stall/hang watchdog (#97).
/// Only runs while `setActive(true)` is engaged (active foreground browser window or
/// in-flight fullscreen transition) so macOS App Nap is unaffected when idle/backgrounded.
/// When the main thread blocks beyond `hangThreshold`, writes a diagnostic event directly
/// from the background queue — capturing freezes even if the user has to force-quit.
public final class MainThreadHangWatchdog: @unchecked Sendable {
    public typealias StallHandler = @Sendable (_ elapsedMs: Int, _ breadcrumb: String, _ isOngoing: Bool) -> Void

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.arch.watchdog.mainthread", qos: .utility)
    private let checkInterval: TimeInterval
    private let stallThreshold: TimeInterval
    private let hangThreshold: TimeInterval
    private let onStall: StallHandler

    private var timer: DispatchSourceTimer?
    private var isActive: Bool = false
    private var pendingPingStart: UInt64?
    private var reportedOngoingForCurrentPing: Bool = false
    private var breadcrumb: String = "idle"

    public init(
        checkInterval: TimeInterval = 0.5,
        stallThreshold: TimeInterval = 0.75,
        hangThreshold: TimeInterval = 1.5,
        onStall: @escaping StallHandler
    ) {
        self.checkInterval = max(0.02, checkInterval)
        self.stallThreshold = max(0.05, stallThreshold)
        self.hangThreshold = max(stallThreshold, hangThreshold)
        self.onStall = onStall
    }

    deinit {
        stop()
    }

    public func recordBreadcrumb(_ value: String) {
        lock.lock()
        breadcrumb = value
        lock.unlock()
    }

    internal var isMonitoring: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive
    }

    public func setActive(_ active: Bool) {
        lock.lock()
        guard isActive != active else {
            lock.unlock()
            return
        }
        isActive = active
        if !active {
            let existingTimer = timer
            timer = nil
            // 停止を報告済みならメインキューからの応答で復旧時間を記録する。
            if !reportedOngoingForCurrentPing { pendingPingStart = nil }
            lock.unlock()
            existingTimer?.cancel()
            return
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(20, Int((checkInterval * 1000).rounded()))
        let leewayMs = min(100, max(10, intervalMs / 4))
        source.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(leewayMs)
        )
        source.setEventHandler { [weak self] in
            self?.tickOnWatchdogQueue()
        }
        timer = source
        lock.unlock()
        source.resume()
    }

    public func stop() {
        setActive(false)
    }

    private func tickOnWatchdogQueue() {
        let now = DispatchTime.now().uptimeNanoseconds

        lock.lock()
        guard isActive else {
            lock.unlock()
            return
        }
        if let start = pendingPingStart {
            let elapsed = Double(now - start) / 1_000_000_000.0
            let shouldReport = elapsed >= hangThreshold && !reportedOngoingForCurrentPing
            let crumb = breadcrumb
            if shouldReport {
                reportedOngoingForCurrentPing = true
            }
            lock.unlock()
            if shouldReport {
                onStall(Int((elapsed * 1000).rounded()), crumb, true)
            }
            return
        }

        pendingPingStart = now
        reportedOngoingForCurrentPing = false
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.handleMainThreadPong(pingStart: now)
        }
    }

    private func handleMainThreadPong(pingStart: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        guard pendingPingStart == pingStart else {
            lock.unlock()
            return
        }
        let elapsed = Double(now - pingStart) / 1_000_000_000.0
        let crumb = breadcrumb
        let wasOngoing = reportedOngoingForCurrentPing
        pendingPingStart = nil
        reportedOngoingForCurrentPing = false
        lock.unlock()

        if elapsed >= stallThreshold || wasOngoing {
            onStall(Int((elapsed * 1000).rounded()), crumb, false)
        }
    }
}

/// Read side of the behavior log, used by the Library drawer's Activity panel.
/// Parsing is line-by-line and forgiving: a line that fails to decode (partial
/// write, hand-edited file) is skipped instead of failing the whole day, so the
/// viewer never breaks on a damaged file.
public enum BehaviorLogReader {
    public static func fileURL(in directory: URL, dayStamp: String) -> URL {
        directory.appendingPathComponent("behavior-\(dayStamp).jsonl")
    }

    /// Day stamps (`yyyy-MM-dd`) that have a log file, newest first.
    public static func availableDayStamps(in directory: URL) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names
            .filter { $0.hasPrefix("behavior-") && $0.hasSuffix(".jsonl") }
            .map { String($0.dropFirst("behavior-".count).dropLast(".jsonl".count)) }
            .sorted(by: >)
    }

    /// All decodable events of one day, newest first. A missing file reads as empty.
    public static func events(in directory: URL, dayStamp: String) -> [BehaviorLogEvent] {
        guard let text = try? String(contentsOf: fileURL(in: directory, dayStamp: dayStamp), encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(BehaviorLogEvent.self, from: Data(line.utf8))
        }
        .sorted { $0.epoch > $1.epoch }
    }
}

extension BrowserStore {
    /// Directory holding the behavior-log files, for the Activity panel's reads.
    public var behaviorLogDirectory: URL {
        stateFileURL.deletingLastPathComponent()
            .appendingPathComponent("BehaviorLog", isDirectory: true)
    }

    /// Single funnel for every behavior-log write. Checks the user's toggle on each
    /// call, so turning the setting off stops recording immediately.
    internal func logBehavior(
        _ kind: String,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        url: String? = nil,
        title: String? = nil,
        detail: String? = nil
    ) {
        guard powerSettings.behaviorLogEnabled else { return }
        behaviorLogger.log(kind: kind, tabID: tabID, spaceID: spaceID, url: url, title: title, detail: detail)
    }

    internal func redactBehaviorLog(urls: Set<String>?) {
        let logger = behaviorLogger
        Task.detached(priority: .utility) { logger.redactPages(urls: urls) }
    }

    internal func tabForLog(_ tabID: UUID) -> BrowserTab? {
        tab(withID: tabID)
    }

    internal func spaceID(ofTab tabID: UUID) -> UUID? {
        switch locateTab(tabID) {
        case .favorite:
            return activeSpaceID
        case .space(let sIdx, _):
            return spaces[sIdx].id
        case nil:
            return nil
        }
    }

    /// Records a diagnostic breadcrumb for the main-thread hang watchdog and optionally
    /// writes a structured diagnostic event into `BehaviorLog` (#97, #99).
    public func recordDiagnosticBreadcrumb(_ label: String) {
        hangWatchdog?.recordBreadcrumb(label)
    }

    public func logDiagnostic(
        _ kind: String,
        tabID: UUID? = nil,
        url: String? = nil,
        detail: String? = nil
    ) {
        if let detail, !detail.isEmpty {
            recordDiagnosticBreadcrumb("\(kind):\(detail)")
        } else {
            recordDiagnosticBreadcrumb(kind)
        }
        logBehavior(
            kind,
            tabID: tabID ?? activeTab?.id,
            spaceID: tabID == nil ? activeSpaceID : tabID.flatMap { spaceID(ofTab: $0) },
            url: url,
            detail: detail
        )
    }

    /// Keeps the main-thread hang watchdog armed ONLY when a browser window is foreground-visible
    /// (or mid-fullscreen-transition) so background/idle App Nap stays unaffected (#97).
    ///
    /// `hasVisibleMainWindow` は `Task` 経由でしか戻らない場面があり、メインキューが
    /// 止まると false のまま固まる。その停止こそ記録したいので、アクティブ中は窓の現状も直接見る。
    internal func syncHangWatchdogState() {
        guard let hangWatchdog else { return }
        let windowOnScreen = isAppActive && !stoppedTabsForWindowClose && isScreenAwake && isUserSessionActive
            && Self.hasLiveVisibleBrowserWindow(in: browserWindowsProvider(), allowActiveKeyFallback: true)
        let shouldMonitor = powerSettings.behaviorLogEnabled
            && (isBrowserForegroundVisible || isFullScreenTransitionInProgress || windowOnScreen)
        hangWatchdog.setActive(shouldMonitor)
    }

    /// Records the termination itself, distinguishing a sleep-triggered quit
    /// (`terminationDetail == "sleepQuit"`, set by `handleSystemWillSleep`) from a
    /// normal quit, then closes the log file before state is saved.
    public func logAppTerminating() {
        hangWatchdog?.stop()
        logBehavior("appTerminating", detail: terminationDetail)
        behaviorLogger.close()
    }
}
