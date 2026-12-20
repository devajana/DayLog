import Foundation
import GRDB

public struct Category: Codable, Equatable, Identifiable, FetchableRecord, PersistableRecord, SoftDeletable {
    public var id: UUID
    public var userId: UUID
    public var name: String
    /// Hex color, e.g. "#4F46E5".
    public var color: String
    /// SF Symbol name.
    public var icon: String?
    public var sortOrder: Int
    public var archivedAt: Int64?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        userId: UUID,
        name: String,
        color: String,
        icon: String? = nil,
        sortOrder: Int = 0,
        archivedAt: Int64? = nil,
        createdAt: Int64,
        updatedAt: Int64? = nil,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.userId = userId
        self.name = name
        self.color = color
        self.icon = icon
        self.sortOrder = sortOrder
        self.archivedAt = archivedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    public static let databaseTableName = "categories"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    enum CodingKeys: String, CodingKey {
        case id, name, color, icon
        case userId = "user_id"
        case sortOrder = "sort_order"
        case archivedAt = "archived_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}
