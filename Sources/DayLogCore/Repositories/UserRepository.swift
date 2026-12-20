import Foundation
import GRDB

public enum UserError: Error, Equatable, LocalizedError {
    case emptyName
    case nameTooLong(max: Int)
    case duplicateName(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Please enter a name."
        case .nameTooLong(let max):
            return "Names can be at most \(max) characters."
        case .duplicateName(let name):
            return "There is already a profile called \u{201C}\(name)\u{201D}."
        case .notFound:
            return "That profile no longer exists."
        }
    }
}

/// Profiles (local users). Every profile gets the default categories when it is created.
public final class UserRepository {
    public static let maxNameLength = 40

    private let database: AppDatabase
    private let clock: AppClock

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    /// Creates a profile and its default categories in one transaction.
    /// Names are trimmed; they must be 1...40 characters and unique among live profiles
    /// (case-insensitive for ASCII letters, enforced by the database).
    public func create(name: String) throws -> User {
        let clean = try Self.validate(name)
        let now = clock.now()
        let user = User(name: clean, createdAt: now)
        do {
            try database.writer.write { db in
                try user.insert(db)
                try DefaultData.seed(userId: user.id, in: db, now: now)
            }
        } catch let error as DatabaseError where Self.isDuplicateName(error) {
            throw UserError.duplicateName(clean)
        }
        return user
    }

    /// All live profiles, oldest first.
    public func list() throws -> [User] {
        try database.writer.read { db in
            try User.live.order(Column("created_at"), Column("name")).fetchAll(db)
        }
    }

    /// The live profile with this id, or nil if it is unknown or deleted.
    public func find(id: UUID) throws -> User? {
        try database.writer.read { db in
            try User.live.filter(Column("id") == id.uuidString).fetchOne(db)
        }
    }

    public func rename(id: UUID, to name: String) throws -> User {
        let clean = try Self.validate(name)
        let now = clock.now()
        do {
            return try database.writer.write { db in
                guard var user = try User.live.filter(Column("id") == id.uuidString).fetchOne(db) else {
                    throw UserError.notFound
                }
                user.name = clean
                user.updatedAt = now
                try user.update(db)
                return user
            }
        } catch let error as DatabaseError where Self.isDuplicateName(error) {
            throw UserError.duplicateName(clean)
        }
    }

    /// Soft-deletes the profile **and everything that belongs to it** (categories, sub categories,
    /// sessions, goals) in one transaction. Nothing is physically removed.
    public func softDelete(id: UUID) throws {
        let now = clock.now()
        try database.writer.write { db in
            guard var user = try User.live.filter(Column("id") == id.uuidString).fetchOne(db) else {
                throw UserError.notFound
            }
            try user.softDelete(db, at: now)
            for table in ["goals", "sessions", "subcategories", "categories"] {
                try db.execute(
                    sql: "UPDATE \(table) SET deleted_at = ?, updated_at = ? WHERE user_id = ? AND deleted_at IS NULL",
                    arguments: [now, now, id.uuidString]
                )
            }
        }
    }

    func modifySettings(id: UUID, json: String) throws -> User {
        let now = clock.now()
        return try database.writer.write { db in
            guard var user = try User.live.filter(Column("id") == id.uuidString).fetchOne(db) else {
                throw UserError.notFound
            }
            guard user.settings != json else { return user }
            user.settings = json
            user.updatedAt = now
            try user.update(db)
            return user
        }
    }

    // MARK: Helpers

    static func validate(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw UserError.emptyName }
        guard trimmed.count <= maxNameLength else { throw UserError.nameTooLong(max: maxNameLength) }
        return trimmed
    }

    private static func isDuplicateName(_ error: DatabaseError) -> Bool {
        error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE
            && (error.message ?? "").contains("idx_users_name_unique")
    }
}
