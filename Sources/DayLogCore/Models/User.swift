import Foundation
import GRDB

public struct User: Codable, Equatable, Identifiable, FetchableRecord, PersistableRecord, SoftDeletable {
    public var id: UUID
    public var name: String
    /// JSON text: timezone, week start, reminder interval, etc. Parsed in a later milestone.
    public var settings: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        name: String,
        settings: String = "{}",
        createdAt: Int64,
        updatedAt: Int64? = nil,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.settings = settings
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    public static let databaseTableName = "users"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    enum CodingKeys: String, CodingKey {
        case id, name, settings
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}
