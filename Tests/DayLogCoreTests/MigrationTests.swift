import XCTest
import GRDB
@testable import DayLogCore

final class MigrationTests: XCTestCase {
    func testMigrationCreatesAllTables() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.read { db in
            for table in ["users", "categories", "subcategories", "sessions", "goals"] {
                XCTAssertTrue(try db.tableExists(table), "Missing table \(table)")
            }
        }
    }

    func testMigrationCreatesAllIndexes() throws {
        let db = try AppDatabase.inMemory()
        let names = try db.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'idx_%'")
        }
        let expected: Set<String> = [
            "idx_categories_user_name",
            "idx_subcategories_unique",
            "idx_one_running_per_user",
            "idx_sessions_user_start",
            "idx_sessions_user_cat_start",
            "idx_sessions_user_subject",
            "idx_users_name_unique",
            "idx_goals_user",
            "idx_goals_current",
        ]
        XCTAssertEqual(Set(names), expected)
    }

    func testForeignKeysAreEnabled() throws {
        let db = try AppDatabase.inMemory()
        let value = try db.writer.read { db in try Int.fetchOne(db, sql: "PRAGMA foreign_keys") }
        XCTAssertEqual(value, 1)
    }

    func testReapplyingMigrationsOnSameConnectionIsANoOp() throws {
        let first = try AppDatabase.inMemory()
        let user = User(name: "Prak", createdAt: 1)
        try first.writer.write { db in try user.insert(db) }

        // Wrapping the same connection again runs the migrator a second time.
        let second = try AppDatabase(first.writer)

        let identifiers = try second.writer.read { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
        }
        XCTAssertEqual(identifiers, Migrations.allIdentifiers)
        let count = try second.writer.read { db in try User.fetchCount(db) }
        XCTAssertEqual(count, 1, "Re-running migrations must not touch existing data")
    }

    func testReopeningDatabaseFileKeepsDataAndDoesNotRemigrate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("daylog.sqlite")
        let user = User(name: "Prak", createdAt: 1)

        do {
            let db = try AppDatabase.onDisk(at: url)
            try db.writer.write { db in try user.insert(db) }
        }

        let reopened = try AppDatabase.onDisk(at: url)
        let names = try reopened.writer.read { db in try User.fetchAll(db).map(\.name) }
        XCTAssertEqual(names, ["Prak"])
        let identifiers = try reopened.writer.read { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
        }
        XCTAssertEqual(identifiers, Migrations.allIdentifiers)
    }

    func testDefaultURLPointsInsideADayLogFolder() throws {
        let url = try AppDatabase.defaultURL()
        XCTAssertEqual(url.lastPathComponent, "daylog.sqlite")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "DayLog")
    }

    func testOnDiskCreatesMissingParentDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("nested", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let url = dir.appendingPathComponent("daylog.sqlite")

        _ = try AppDatabase.onDisk(at: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
