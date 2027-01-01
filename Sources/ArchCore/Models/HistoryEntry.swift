import Foundation

public struct HistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    /// User-assigned display name set via inline tab rename (#74). When non-empty, overrides live page titles.
    public var customTitle: String?
    public var urlString: String
    public var visitedAt: Date
    public var spaceID: UUID?
    /// Whether the user archived this history entry into the Archive tab (#145).
    public var isArchived: Bool
    /// Timestamp when the entry was archived, if archived (#145).
    public var archivedAt: Date?
    /// 使っていないタブの自動整理でアーカイブされたか。手で残したものと違い、一定期間で消える。
    public var isAutoArchived: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        urlString: String,
        visitedAt: Date = Date(),
        spaceID: UUID? = nil,
        isArchived: Bool = false,
        archivedAt: Date? = nil,
        isAutoArchived: Bool = false
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
        self.spaceID = spaceID
        self.isArchived = isArchived
        self.archivedAt = archivedAt
        self.isAutoArchived = isAutoArchived
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, customTitle, urlString, visitedAt, spaceID, isArchived, archivedAt, isAutoArchived
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        urlString = try c.decode(String.self, forKey: .urlString)
        visitedAt = try c.decode(Date.self, forKey: .visitedAt)
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        isAutoArchived = try c.decodeIfPresent(Bool.self, forKey: .isAutoArchived) ?? false
    }

    public var url: URL? {
        URL(string: urlString)
    }

    public var displayHost: String {
        URLResolver.host(for: url) ?? urlString
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? displayHost : trimmed
    }
}
