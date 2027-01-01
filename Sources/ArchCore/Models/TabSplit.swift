import Foundation

/// 左右に並べた 2 つのタブ。スペースごとに 1 組だけ持つ。
public struct TabSplit: Codable, Hashable, Sendable {
    public static let ratioRange = 0.2...0.8

    public var leadingID: UUID
    public var trailingID: UUID
    /// 左側の幅の割合。
    public var ratio: Double

    public init(leadingID: UUID, trailingID: UUID, ratio: Double = 0.5) {
        self.leadingID = leadingID
        self.trailingID = trailingID
        self.ratio = ratio
    }

    public func contains(_ id: UUID) -> Bool { id == leadingID || id == trailingID }

    public func partner(of id: UUID) -> UUID? {
        switch id {
        case leadingID: return trailingID
        case trailingID: return leadingID
        default: return nil
        }
    }
}
