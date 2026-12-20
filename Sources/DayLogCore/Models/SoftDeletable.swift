import GRDB

/// Records that are never physically deleted: `deleted_at` is set instead.
///
/// Always read through `live` (not `all()`) so deleted rows stay out of the app.
public protocol SoftDeletable: MutablePersistableRecord {
    var deletedAt: Int64? { get set }
    var updatedAt: Int64 { get set }
}

extension SoftDeletable {
    /// Every row that has not been soft-deleted.
    public static var live: QueryInterfaceRequest<Self> {
        Self.all().filter(Column("deleted_at") == nil)
    }

    /// Marks the row deleted and bumps `updated_at` (sync will rely on it later).
    public mutating func softDelete(_ db: Database, at now: Int64) throws {
        deletedAt = now
        updatedAt = now
        try update(db)
    }
}
