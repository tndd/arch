import Foundation

/// One line of the behavior log ("strong history"). Timestamps are recorded twice —
/// ISO 8601 with the local timezone offset for humans, and UNIX epoch seconds for
/// machine joins — so entries can be lined up against Facet's battery / sleep data
/// by time. Optional fields are omitted from the JSON when absent.
public struct BehaviorLogEvent: Codable, Sendable {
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
@MainActor
public final class BehaviorLogger {
    public static let retentionDays = 14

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
        ensureOpen(dayStamp: dayStampFormatter.string(from: now))
        guard let fileHandle else { return }
        var line = data
        line.append(0x0A)
        try? fileHandle.write(contentsOf: line)
    }

    public func close() {
        if let fileHandle {
            try? fileHandle.close()
        }
        fileHandle = nil
        openDayStamp = ""
    }

    private func ensureOpen(dayStamp: String) {
        if fileHandle != nil, openDayStamp == dayStamp { return }
        close()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneOldFiles()
        let fileURL = directory.appendingPathComponent("behavior-\(dayStamp).jsonl")
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        _ = handle.seekToEndOfFile()
        fileHandle = handle
        openDayStamp = dayStamp
    }

    private func pruneOldFiles() {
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

    internal func tabForLog(_ tabID: UUID) -> BrowserTab? {
        if let favorite = sharedFavorites.first(where: { $0.id == tabID }) {
            return favorite
        }
        for space in spaces {
            if let tab = space.tabs.first(where: { $0.id == tabID }) {
                return tab
            }
        }
        return nil
    }

    internal func spaceID(ofTab tabID: UUID) -> UUID? {
        if sharedFavorites.contains(where: { $0.id == tabID }) {
            return activeSpaceID
        }
        for space in spaces where space.tabs.contains(where: { $0.id == tabID }) {
            return space.id
        }
        return nil
    }

    /// Records the termination itself, distinguishing a sleep-triggered quit
    /// (`terminationDetail == "sleepQuit"`, set by `handleSystemWillSleep`) from a
    /// normal quit, then closes the log file before state is saved.
    public func logAppTerminating() {
        logBehavior("appTerminating", detail: terminationDetail)
        behaviorLogger.close()
    }
}
