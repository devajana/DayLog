import XCTest
import GRDB
@testable import DayLogCore

/// Migration v2 (unique profile names), including upgrading a database that already exists at v1.
final class MigrationV2Tests: XCTestCase {

    private func v1OnlyQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(configuration: AppDatabase.makeConfiguration())
        try AppDatabase.migrator.migrate(queue, upTo: Migrations.v1Identifier)
        return queue
    }

    private func appliedMigrations(_ writer: any DatabaseWriter) throws -> [String] {
        try writer.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
    }

    func testUpgradingFromV1KeepsAllExistingData() throws {
        let queue = try v1OnlyQueue()
        let user = User(name: "Prak", createdAt: 1)
        let category = Category(userId: user.id, name: "Study", color: "#000000", createdAt: 1)
        let session = Session(userId: user.id, categoryId: category.id, startAt: 10, endAt: 20, endReason: .manual, note: "kept", createdAt: 10)
        try queue.write { db in
            try user.insert(db)
            try category.insert(db)
            try session.insert(db)
        }
        XCTAssertEqual(try appliedMigrations(queue), [Migrations.v1Identifier])

        let upgraded = try AppDatabase(queue)

        XCTAssertEqual(try appliedMigrations(queue), Migrations.allIdentifiers)
        try upgraded.writer.read { db in
            XCTAssertEqual(try User.fetchAll(db), [user])
            XCTAssertEqual(try Category.fetchAll(db), [category])
            XCTAssertEqual(try Session.fetchAll(db), [session])
            // (GRDB's `indexes(on:)` skips expression indexes, so ask SQLite's catalog directly.)
            let sql = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_users_name_unique'"
            XCTAssertEqual(try Int.fetchOne(db, sql: sql), 1)
        }
    }

    func testVersionOneAllowedDuplicateNamesWhichIsWhyV2Exists() throws {
        let queue = try v1OnlyQueue()
        XCTAssertNoThrow(try queue.write { db in
            try User(name: "Prak", createdAt: 1).insert(db)
            try User(name: "Prak", createdAt: 2).insert(db)
        })
    }

    func testUpgradeFailsLoudlyAndSafelyIfV1AlreadyHasDuplicateNames() throws {
        // No shipped app has v1 data, but if one ever did, the upgrade must fail without corrupting anything.
        let queue = try v1OnlyQueue()
        try queue.write { db in
            try User(name: "Prak", createdAt: 1).insert(db)
            try User(name: "prak", createdAt: 2).insert(db)
        }
        XCTAssertThrowsError(try AppDatabase(queue))
        XCTAssertEqual(try appliedMigrations(queue), [Migrations.v1Identifier], "v2 must not be recorded as applied")
        XCTAssertEqual(try queue.read { try User.fetchCount($0) }, 2, "Existing rows must be untouched")
    }

    func testFreshDatabaseRejectsDuplicateNamesIgnoringCase() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { try User(name: "Prak", createdAt: 1).insert($0) }
        XCTAssertConstraintViolation(try db.writer.write { try User(name: "Prak", createdAt: 2).insert($0) })
        XCTAssertConstraintViolation(try db.writer.write { try User(name: "PRAK", createdAt: 2).insert($0) })
        XCTAssertConstraintViolation(try db.writer.write { try User(name: "prak", createdAt: 2).insert($0) })
    }

    func testDifferentNamesAreAcceptedByTheIndex() throws {
        let db = try AppDatabase.inMemory()
        XCTAssertNoThrow(try db.writer.write { db in
            try User(name: "Prak", createdAt: 1).insert(db)
            try User(name: "Prakruthi", createdAt: 1).insert(db)
        })
    }

    func testSoftDeletedProfileFreesItsNameAtTheDatabaseLevel() throws {
        let db = try AppDatabase.inMemory()
        var first = User(name: "Prak", createdAt: 1)
        try db.writer.write { dbc in
            try first.insert(dbc)
            try first.softDelete(dbc, at: 5)
        }
        XCTAssertNoThrow(try db.writer.write { try User(name: "Prak", createdAt: 6).insert($0) })
    }

    func testCaseFoldingIsAsciiOnlyAndThatIsAKnownLimit() throws {
        // SQLite's lower() only folds ASCII, so these two are treated as different names.
        let db = try AppDatabase.inMemory()
        XCTAssertNoThrow(try db.writer.write { db in
            try User(name: "Émile", createdAt: 1).insert(db)
            try User(name: "émile", createdAt: 1).insert(db)
        })
    }

    func testRunningMigrationsTwiceDoesNotReapplyV2() throws {
        let first = try AppDatabase.inMemory()
        let second = try AppDatabase(first.writer)
        XCTAssertEqual(try appliedMigrations(second.writer), Migrations.allIdentifiers)
    }
}
