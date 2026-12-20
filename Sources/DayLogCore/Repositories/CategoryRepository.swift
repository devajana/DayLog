import Foundation
import GRDB

public enum CategoryError: Error, Equatable, LocalizedError {
    case emptyName
    case nameTooLong(max: Int)
    /// A live, unarchived item already has this name (ignoring A to Z case).
    case duplicateName(String)
    /// An archived item already has this name: restore it instead of creating a second one.
    case duplicateArchivedName(String)
    case invalidColor(String)
    case notFound
    /// The item has logged sessions, so deleting it would damage history. Archive it instead.
    case hasHistory
    /// A timer is running in this category right now.
    case timerRunning
    /// A reorder request did not list exactly the items being reordered.
    case reorderMismatch

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Please enter a name."
        case .nameTooLong(let max):
            return "Names can be at most \(max) characters."
        case .duplicateName(let name):
            return "\u{201C}\(name)\u{201D} already exists."
        case .duplicateArchivedName(let name):
            return "\u{201C}\(name)\u{201D} is archived. Restore it from the Archived section instead."
        case .invalidColor:
            return "That color isn't valid."
        case .notFound:
            return "That item no longer exists."
        case .hasHistory:
            return "This has logged sessions, so it can't be deleted. Archive it instead: it disappears from the pickers and your history stays."
        case .timerRunning:
            return "A timer is running in this category. Stop it first."
        case .reorderMismatch:
            return "The list changed while you were reordering. Please try again."
        }
    }
}

/// A profile's categories and their sub categories (subjects and activities): reading, adding, renaming,
/// archiving, restoring, reordering and deleting.
///
/// Rules:
/// - Every query is scoped by `user_id`; another profile's ids behave as if they don't exist (`notFound`).
/// - Names are trimmed, 1...40 characters, unique ignoring A to Z case among live items of the same scope
///   (a profile's categories; a category's subjects; a category's activities). Archived items keep their name.
/// - Archiving hides an item from pickers but keeps it, and every session that uses it, in history.
/// - Deleting is only allowed for items that no session uses; otherwise `hasHistory`.
/// - Every change bumps `updated_at` (sync will rely on it later).
public final class CategoryRepository {
    public static let maxNameLength = 40

    private let database: AppDatabase
    private let clock: AppClock

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    // MARK: - Reading

    /// Live categories for the profile, in display order (archived ones hidden unless requested).
    public func categories(for userId: UUID, includeArchived: Bool = false) throws -> [Category] {
        try database.writer.read { db in
            var request = Category.live.filter(Column("user_id") == userId.uuidString)
            if !includeArchived {
                request = request.filter(Column("archived_at") == nil)
            }
            return try request.order(Column("sort_order"), Column("name")).fetchAll(db)
        }
    }

    /// Live sub categories of one category, optionally of one kind, in display order.
    public func subcategories(
        for userId: UUID,
        categoryId: UUID,
        kind: SubcategoryKind? = nil,
        includeArchived: Bool = false
    ) throws -> [Subcategory] {
        try database.writer.read { db in
            var request = Subcategory.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("category_id") == categoryId.uuidString)
            if let kind {
                request = request.filter(Column("kind") == kind.rawValue)
            }
            if !includeArchived {
                request = request.filter(Column("archived_at") == nil)
            }
            return try request.order(Column("sort_order"), Column("name")).fetchAll(db)
        }
    }

    /// Ids of this profile's categories and sub categories that at least one live session uses.
    /// The screens use it to offer Delete only where it is allowed.
    public func idsWithHistory(for userId: UUID) throws -> Set<UUID> {
        try database.writer.read { db in
            let rows = try String.fetchAll(db, sql: """
                SELECT category_id FROM sessions WHERE user_id = :u AND deleted_at IS NULL
                UNION SELECT subject_id FROM sessions WHERE user_id = :u AND deleted_at IS NULL AND subject_id IS NOT NULL
                UNION SELECT activity_id FROM sessions WHERE user_id = :u AND deleted_at IS NULL AND activity_id IS NOT NULL
                """, arguments: ["u": userId.uuidString])
            return Set(rows.compactMap(UUID.init(uuidString:)))
        }
    }

    /// The category to offer "Add your first subject" for: the profile's active category named Study
    /// (ignoring case), but only while the profile has no live subjects at all. Nil means no prompt.
    public func firstSubjectPromptCategory(for userId: UUID) throws -> Category? {
        try database.writer.read { db in
            let subjects = try Subcategory.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("kind") == SubcategoryKind.subject.rawValue)
                .fetchCount(db)
            guard subjects == 0 else { return nil }
            return try Category.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("archived_at") == nil)
                .filter(sql: "lower(name) = lower(?)", arguments: [DefaultData.studyCategoryName])
                .fetchOne(db)
        }
    }

    // MARK: - Categories

    public func addCategory(userId: UUID, name: String, color: String, icon: String? = nil) throws -> Category {
        let clean = try Self.validate(name)
        let cleanColor = try Self.validateColor(color)
        let now = clock.now()
        return try database.writer.write { db in
            guard try User.live.filter(Column("id") == userId.uuidString).fetchCount(db) == 1 else {
                throw CategoryError.notFound
            }
            try Self.checkCategoryNameFree(db, userId: userId, name: clean, excluding: nil)
            let next = try Int.fetchOne(
                db, sql: "SELECT COALESCE(MAX(sort_order) + 1, 0) FROM categories WHERE user_id = ? AND deleted_at IS NULL",
                arguments: [userId.uuidString]
            ) ?? 0
            let category = Category(
                userId: userId, name: clean, color: cleanColor, icon: Self.clean(icon),
                sortOrder: next, createdAt: now
            )
            try category.insert(db)
            return category
        }
    }

    public func renameCategory(userId: UUID, id: UUID, to name: String) throws -> Category {
        let clean = try Self.validate(name)
        return try modifyCategory(userId: userId, id: id) { db, category in
            try Self.checkCategoryNameFree(db, userId: userId, name: clean, excluding: id)
            category.name = clean
        }
    }

    /// Changes the color and SF Symbol icon (nil or blank removes the icon).
    public func updateCategoryAppearance(userId: UUID, id: UUID, color: String, icon: String?) throws -> Category {
        let cleanColor = try Self.validateColor(color)
        return try modifyCategory(userId: userId, id: id) { _, category in
            category.color = cleanColor
            category.icon = Self.clean(icon)
        }
    }

    /// Hides the category (and so its sub categories) from Home and the pickers. History is kept.
    /// Not allowed while a timer runs in it. Archiving an archived category changes nothing.
    public func archiveCategory(userId: UUID, id: UUID) throws -> Category {
        let now = clock.now()
        return try modifyCategory(userId: userId, id: id, touch: { $0.archivedAt == nil }) { db, category in
            guard category.archivedAt == nil else { return }
            if try Self.hasRunningSession(db, userId: userId, categoryId: id) {
                throw CategoryError.timerRunning
            }
            category.archivedAt = now
        }
    }

    /// Brings an archived category back, at the end of the list.
    public func restoreCategory(userId: UUID, id: UUID) throws -> Category {
        try modifyCategory(userId: userId, id: id, touch: { $0.archivedAt != nil }) { db, category in
            guard category.archivedAt != nil else { return }
            category.archivedAt = nil
            category.sortOrder = try Int.fetchOne(
                db, sql: """
                    SELECT COALESCE(MAX(sort_order) + 1, 0) FROM categories
                    WHERE user_id = ? AND deleted_at IS NULL AND archived_at IS NULL
                    """,
                arguments: [userId.uuidString]
            ) ?? 0
        }
    }

    /// Sets the display order of the profile's **active** categories. `orderedIds` must list each of them exactly once.
    public func reorderCategories(userId: UUID, orderedIds: [UUID]) throws {
        let now = clock.now()
        try database.writer.write { db in
            let current = try Category.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("archived_at") == nil)
                .fetchAll(db)
            try Self.applyOrder(db, items: current, orderedIds: orderedIds, now: now)
        }
    }

    /// Soft-deletes a category, its sub categories and its goals, but only if no session uses it (`hasHistory` otherwise).
    public func deleteCategory(userId: UUID, id: UUID) throws {
        let now = clock.now()
        try database.writer.write { db in
            guard var category = try Self.fetchCategory(db, userId: userId, id: id) else {
                throw CategoryError.notFound
            }
            let used = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM sessions WHERE user_id = ? AND category_id = ? AND deleted_at IS NULL",
                arguments: [userId.uuidString, id.uuidString]
            ) ?? 0
            guard used == 0 else { throw CategoryError.hasHistory }
            try category.softDelete(db, at: now)
            try db.execute(
                sql: """
                    UPDATE subcategories SET deleted_at = ?, updated_at = ?
                    WHERE user_id = ? AND category_id = ? AND deleted_at IS NULL
                    """,
                arguments: [now, now, userId.uuidString, id.uuidString]
            )
            // Goals on a deleted category have nothing left to measure.
            try db.execute(
                sql: "UPDATE goals SET deleted_at = ?, updated_at = ? WHERE user_id = ? AND category_id = ? AND deleted_at IS NULL",
                arguments: [now, now, userId.uuidString, id.uuidString]
            )
        }
    }

    // MARK: - Sub categories (subjects and activities)

    public func addSubcategory(userId: UUID, categoryId: UUID, kind: SubcategoryKind, name: String) throws -> Subcategory {
        let clean = try Self.validate(name)
        let now = clock.now()
        return try database.writer.write { db in
            guard try Self.fetchCategory(db, userId: userId, id: categoryId) != nil else {
                throw CategoryError.notFound
            }
            try Self.checkSubcategoryNameFree(db, userId: userId, categoryId: categoryId, kind: kind, name: clean, excluding: nil)
            let next = try Int.fetchOne(
                db, sql: """
                    SELECT COALESCE(MAX(sort_order) + 1, 0) FROM subcategories
                    WHERE user_id = ? AND category_id = ? AND kind = ? AND deleted_at IS NULL
                    """,
                arguments: [userId.uuidString, categoryId.uuidString, kind.rawValue]
            ) ?? 0
            let item = Subcategory(
                userId: userId, categoryId: categoryId, kind: kind, name: clean, sortOrder: next, createdAt: now
            )
            try item.insert(db)
            return item
        }
    }

    public func renameSubcategory(userId: UUID, id: UUID, to name: String) throws -> Subcategory {
        let clean = try Self.validate(name)
        return try modifySubcategory(userId: userId, id: id) { db, item in
            try Self.checkSubcategoryNameFree(
                db, userId: userId, categoryId: item.categoryId, kind: item.kind, name: clean, excluding: id
            )
            item.name = clean
        }
    }

    /// Hides a subject or activity from the pickers; sessions that used it keep it. Safe while a timer uses it.
    public func archiveSubcategory(userId: UUID, id: UUID) throws -> Subcategory {
        let now = clock.now()
        return try modifySubcategory(userId: userId, id: id, touch: { $0.archivedAt == nil }) { _, item in
            if item.archivedAt == nil { item.archivedAt = now }
        }
    }

    /// Brings an archived subject or activity back, at the end of its list.
    public func restoreSubcategory(userId: UUID, id: UUID) throws -> Subcategory {
        try modifySubcategory(userId: userId, id: id, touch: { $0.archivedAt != nil }) { db, item in
            guard item.archivedAt != nil else { return }
            item.archivedAt = nil
            item.sortOrder = try Int.fetchOne(
                db, sql: """
                    SELECT COALESCE(MAX(sort_order) + 1, 0) FROM subcategories
                    WHERE user_id = ? AND category_id = ? AND kind = ? AND deleted_at IS NULL AND archived_at IS NULL
                    """,
                arguments: [userId.uuidString, item.categoryId.uuidString, item.kind.rawValue]
            ) ?? 0
        }
    }

    /// Sets the display order of a category's **active** subjects or activities. Must list each exactly once.
    public func reorderSubcategories(userId: UUID, categoryId: UUID, kind: SubcategoryKind, orderedIds: [UUID]) throws {
        let now = clock.now()
        try database.writer.write { db in
            let current = try Subcategory.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("category_id") == categoryId.uuidString)
                .filter(Column("kind") == kind.rawValue)
                .filter(Column("archived_at") == nil)
                .fetchAll(db)
            try Self.applyOrder(db, items: current, orderedIds: orderedIds, now: now)
        }
    }

    /// Soft-deletes a subject or activity (and goals on it) that no session uses (`hasHistory` otherwise).
    public func deleteSubcategory(userId: UUID, id: UUID) throws {
        let now = clock.now()
        try database.writer.write { db in
            guard var item = try Self.fetchSubcategory(db, userId: userId, id: id) else {
                throw CategoryError.notFound
            }
            let used = try Int.fetchOne(
                db, sql: """
                    SELECT COUNT(*) FROM sessions
                    WHERE user_id = :u AND deleted_at IS NULL AND (subject_id = :id OR activity_id = :id)
                    """,
                arguments: ["u": userId.uuidString, "id": id.uuidString]
            ) ?? 0
            guard used == 0 else { throw CategoryError.hasHistory }
            try item.softDelete(db, at: now)
            try db.execute(
                sql: """
                    UPDATE goals SET deleted_at = :now, updated_at = :now
                    WHERE user_id = :u AND deleted_at IS NULL AND (subject_id = :id OR activity_id = :id)
                    """,
                arguments: ["now": now, "u": userId.uuidString, "id": id.uuidString]
            )
        }
    }

    // MARK: - Helpers

    static func validate(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CategoryError.emptyName }
        guard trimmed.count <= maxNameLength else { throw CategoryError.nameTooLong(max: maxNameLength) }
        return trimmed
    }

    /// Accepts "#RRGGBB" (any case, surrounding spaces ignored) and returns it uppercased.
    static func validateColor(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexDigits = trimmed.dropFirst()
        guard trimmed.count == 7, trimmed.first == "#",
              hexDigits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw CategoryError.invalidColor(raw)
        }
        return trimmed.uppercased()
    }

    private static func clean(_ icon: String?) -> String? {
        guard let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func fetchCategory(_ db: Database, userId: UUID, id: UUID) throws -> Category? {
        try Category.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("id") == id.uuidString)
            .fetchOne(db)
    }

    private static func fetchSubcategory(_ db: Database, userId: UUID, id: UUID) throws -> Subcategory? {
        try Subcategory.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("id") == id.uuidString)
            .fetchOne(db)
    }

    private static func hasRunningSession(_ db: Database, userId: UUID, categoryId: UUID) throws -> Bool {
        try Session.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("category_id") == categoryId.uuidString)
            .filter(Column("end_at") == nil)
            .fetchCount(db) > 0
    }

    /// Throws `duplicateName` / `duplicateArchivedName` if another live category of the profile has this name.
    /// Same folding as the database index: SQLite's `lower()`, A to Z only.
    private static func checkCategoryNameFree(_ db: Database, userId: UUID, name: String, excluding: UUID?) throws {
        var request = Category.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(sql: "lower(name) = lower(?)", arguments: [name])
        if let excluding {
            request = request.filter(Column("id") != excluding.uuidString)
        }
        if let clash = try request.fetchOne(db) {
            throw clash.archivedAt == nil ? CategoryError.duplicateName(name) : .duplicateArchivedName(clash.name)
        }
    }

    private static func checkSubcategoryNameFree(
        _ db: Database, userId: UUID, categoryId: UUID, kind: SubcategoryKind, name: String, excluding: UUID?
    ) throws {
        var request = Subcategory.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("category_id") == categoryId.uuidString)
            .filter(Column("kind") == kind.rawValue)
            .filter(sql: "lower(name) = lower(?)", arguments: [name])
        if let excluding {
            request = request.filter(Column("id") != excluding.uuidString)
        }
        if let clash = try request.fetchOne(db) {
            throw clash.archivedAt == nil ? CategoryError.duplicateName(name) : .duplicateArchivedName(clash.name)
        }
    }

    /// Loads a live category of the profile, lets `change` edit it, and saves it with a new `updated_at`
    /// when `touch` says the change does something (so repeated archive/restore calls leave the row alone).
    private func modifyCategory(
        userId: UUID, id: UUID,
        touch: (Category) -> Bool = { _ in true },
        _ change: (Database, inout Category) throws -> Void
    ) throws -> Category {
        let now = clock.now()
        return try database.writer.write { db in
            guard var category = try Self.fetchCategory(db, userId: userId, id: id) else {
                throw CategoryError.notFound
            }
            let shouldSave = touch(category)
            try change(db, &category)
            if shouldSave {
                category.updatedAt = now
                try category.update(db)
            }
            return category
        }
    }

    private func modifySubcategory(
        userId: UUID, id: UUID,
        touch: (Subcategory) -> Bool = { _ in true },
        _ change: (Database, inout Subcategory) throws -> Void
    ) throws -> Subcategory {
        let now = clock.now()
        return try database.writer.write { db in
            guard var item = try Self.fetchSubcategory(db, userId: userId, id: id) else {
                throw CategoryError.notFound
            }
            let shouldSave = touch(item)
            try change(db, &item)
            if shouldSave {
                item.updatedAt = now
                try item.update(db)
            }
            return item
        }
    }

    /// Writes `sort_order = position` for every item whose position changed. `orderedIds` must be a
    /// permutation of the items' ids, or nothing is written.
    private static func applyOrder<T: Orderable>(_ db: Database, items: [T], orderedIds: [UUID], now: Int64) throws {
        guard orderedIds.count == items.count, Set(orderedIds) == Set(items.map(\.id)) else {
            throw CategoryError.reorderMismatch
        }
        let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for (position, id) in orderedIds.enumerated() {
            guard var item = byId[id], item.sortOrder != position else { continue }
            item.sortOrder = position
            item.updatedAt = now
            try item.update(db)
        }
    }
}

/// Records with a display order, so one reorder routine serves categories and sub categories.
protocol Orderable: SoftDeletable, Identifiable where ID == UUID {
    var sortOrder: Int { get set }
}

extension Category: Orderable {}
extension Subcategory: Orderable {}
