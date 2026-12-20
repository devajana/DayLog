import Foundation
import GRDB

public enum SubcategoryKind: String, Codable, CaseIterable, DatabaseValueConvertible {
    case subject
    case activity

    /// Section title in the settings screens ("Subjects", "Activities").
    public var pluralTitle: String {
        switch self {
        case .subject: return "Subjects"
        case .activity: return "Activities"
        }
    }

    /// Lowercase singular for prompts ("subject", "activity").
    public var singularName: String { rawValue }
}

/// A sub category of a `Category`.
/// Study: subjects (user-defined) and activities (Lecture, Self-study, Test).
/// Workout: activities (Walk, Run, Strength training).
public struct Subcategory: Codable, Equatable, Identifiable, FetchableRecord, PersistableRecord, SoftDeletable {
    public var id: UUID
    public var userId: UUID
    public var categoryId: UUID
    public var kind: SubcategoryKind
    public var name: String
    public var sortOrder: Int
    public var archivedAt: Int64?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: UUID = UUID(),
        userId: UUID,
        categoryId: UUID,
        kind: SubcategoryKind,
        name: String,
        sortOrder: Int = 0,
        archivedAt: Int64? = nil,
        createdAt: Int64,
        updatedAt: Int64? = nil,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.userId = userId
        self.categoryId = categoryId
        self.kind = kind
        self.name = name
        self.sortOrder = sortOrder
        self.archivedAt = archivedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    public static let databaseTableName = "subcategories"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    enum CodingKeys: String, CodingKey {
        case id, kind, name
        case userId = "user_id"
        case categoryId = "category_id"
        case sortOrder = "sort_order"
        case archivedAt = "archived_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}
