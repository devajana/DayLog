import XCTest
import GRDB
@testable import DayLogCore

/// Migration v3 (category and sub category names unique ignoring case), including upgrading an existing database.
final class MigrationV3Tests: XCTestCase {

    private func v2OnlyQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(configuration: AppDatabase.makeConfiguration())
        try AppDatabase.migrator.migrate(queue, upTo: Migrations.v2Identifier)
        return queue
    }

    private func appliedMigrations(_ writer: any DatabaseWriter) throws -> [String] {
        try writer.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
    }

    func testUpgradingFromV2KeepsAllExistingData() throws {
        let queue = try v2OnlyQueue()
        let user = User(name: "Prak", createdAt: 1)
        let study = Category(userId: user.id, name: "Study", color: "#000000", createdAt: 1)
        let run = Subcategory(userId: user.id, categoryId: study.id, kind: .activity, name: "Run", createdAt: 1)
        let session = Session(userId: user.id, categoryId: study.id, activityId: run.id, startAt: 10, endAt: 20, endReason: .manual, createdAt: 10)
        try queue.write { db in
            try user.insert(db)
            try study.insert(db)
            try run.insert(db)
            try session.insert(db)
        }
        let upgraded = try AppDatabase(queue)
        XCTAssertEqual(try appliedMigrations(queue), Migrations.allIdentifiers)
        try upgraded.writer.read { db in
            XCTAssertEqual(try Category.fetchAll(db), [study])
            XCTAssertEqual(try Subcategory.fetchAll(db), [run])
            XCTAssertEqual(try Session.fetchAll(db), [session])
        }
    }

    func testV2AllowedCaseOnlyDuplicatesAndV3DoesNot() throws {
        let queue = try v2OnlyQueue()
        let user = User(name: "Prak", createdAt: 1)
        try queue.write { db in
            try user.insert(db)
            try Category(userId: user.id, name: "Study", color: "#000000", createdAt: 1).insert(db)
            try Category(userId: user.id, name: "study", color: "#000000", createdAt: 1).insert(db)  // allowed before v3
        }
        XCTAssertThrowsError(try AppDatabase(queue), "upgrading over case-only duplicates must fail loudly, not lose data")
        XCTAssertEqual(try appliedMigrations(queue), [Migrations.v1Identifier, Migrations.v2Identifier], "v3 not recorded")
        XCTAssertEqual(try queue.read { try Category.fetchCount($0) }, 2, "nothing was removed")
        XCTAssertEqual(
            try queue.read { try String.fetchOne($0, sql: "SELECT sql FROM sqlite_master WHERE name = 'idx_categories_user_name'") }?
                .contains("lower"),
            false, "the failed upgrade rolled back to the old index"
        )
    }

    func testIndexesKeepTheirNamesAndUseLower() throws {
        let db = try AppDatabase.inMemory()
        let sql = try db.writer.read { db in
            try [String: String](uniqueKeysWithValues: Row.fetchAll(
                db, sql: "SELECT name, sql FROM sqlite_master WHERE name IN ('idx_categories_user_name', 'idx_subcategories_unique')"
            ).map { ($0["name"], $0["sql"]) })
        }
        XCTAssertEqual(sql.count, 2)
        XCTAssertTrue(sql["idx_categories_user_name"]?.contains("lower(name)") ?? false)
        XCTAssertTrue(sql["idx_subcategories_unique"]?.contains("lower(name)") ?? false)
    }

    func testDeletedRowsFreeTheirNameAndArchivedRowsKeepIt() throws {
        let db = try AppDatabase.inMemory()
        let user = User(name: "Prak", createdAt: 1)
        var gone = Category(userId: user.id, name: "Music", color: "#000000", createdAt: 1)
        let shelved = Category(userId: user.id, name: "Art", color: "#000000", archivedAt: 3, createdAt: 1)
        try db.writer.write { db in
            try user.insert(db)
            try gone.insert(db)
            try gone.softDelete(db, at: 2)
            try shelved.insert(db)
        }
        XCTAssertNoThrow(try db.writer.write { try Category(userId: user.id, name: "MUSIC", color: "#000000", createdAt: 4).insert($0) })
        XCTAssertConstraintViolation(try db.writer.write { try Category(userId: user.id, name: "art", color: "#000000", createdAt: 4).insert($0) })
    }
}
