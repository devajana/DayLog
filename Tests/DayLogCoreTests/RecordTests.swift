import XCTest
import GRDB
@testable import DayLogCore

/// Records must survive a round trip to SQLite unchanged and be stored in the documented format.
final class RecordTests: XCTestCase {

    private func fetchSession(_ f: Fixture, id: UUID) throws -> Session? {
        try f.db.writer.read { db in
            try Session.filter(Column("id") == id.uuidString).fetchOne(db)
        }
    }

    func testFullySpecifiedSessionRoundTrips() throws {
        let f = try makeFixture()
        let subject = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 1)
        let activity = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Lecture", createdAt: 1)
        let original = Session(
            userId: f.user.id, categoryId: f.study.id,
            subjectId: subject.id, activityId: activity.id,
            startAt: 1_000, endAt: 4_600, endReason: .unansweredCheckIn,
            checkInInterval: 900, checkInsAnswered: 3,
            note: "Chapter 4, derivatives",
            createdAt: 1_000, updatedAt: 4_700, deletedAt: nil
        )
        try f.db.writer.write { db in
            try subject.insert(db)
            try activity.insert(db)
            try original.insert(db)
        }
        XCTAssertEqual(try fetchSession(f, id: original.id), original)
    }

    func testRunningSessionWithNoOptionalFieldsRoundTrips() throws {
        let f = try makeFixture()
        let original = Session(userId: f.user.id, categoryId: f.workout.id, startAt: 2_000, createdAt: 2_000)
        try f.db.writer.write { try original.insert($0) }
        let stored = try fetchSession(f, id: original.id)
        XCTAssertEqual(stored, original)
        XCTAssertNil(stored?.endAt)
        XCTAssertNil(stored?.endReason)
        XCTAssertNil(stored?.note)
        XCTAssertEqual(stored?.checkInInterval, 1800)
        XCTAssertEqual(stored?.checkInsAnswered, 0)
    }

    func testUserCategoryAndSubcategoryRoundTrip() throws {
        let f = try makeFixture()
        let sub = Subcategory(userId: f.user.id, categoryId: f.workout.id, kind: .activity, name: "Strength training", sortOrder: 2, createdAt: 7)
        try f.db.writer.write { try sub.insert($0) }
        try f.db.writer.read { db in
            XCTAssertEqual(try User.filter(Column("id") == f.user.id.uuidString).fetchOne(db), f.user)
            XCTAssertEqual(try Category.filter(Column("id") == f.workout.id.uuidString).fetchOne(db), f.workout)
            XCTAssertEqual(try Subcategory.filter(Column("id") == sub.id.uuidString).fetchOne(db), sub)
        }
    }

    func testStoredFormatMatchesTheSchemaDocument() throws {
        let f = try makeFixture()
        let s = Session(
            userId: f.user.id, categoryId: f.study.id,
            startAt: 1_000, endAt: 2_000, endReason: .unansweredCheckIn,
            createdAt: 1_000
        )
        try f.db.writer.write { try s.insert($0) }
        let row = try f.db.writer.read { db in try Row.fetchOne(db, sql: "SELECT * FROM sessions") }
        let unwrapped = try XCTUnwrap(row)
        XCTAssertEqual(unwrapped["id"] as String, s.id.uuidString, "UUIDs are stored as uppercase text")
        XCTAssertEqual(unwrapped["user_id"] as String, f.user.id.uuidString)
        XCTAssertEqual(unwrapped["category_id"] as String, f.study.id.uuidString)
        XCTAssertEqual(unwrapped["start_at"] as Int64, 1_000)
        XCTAssertEqual(unwrapped["end_at"] as Int64, 2_000)
        XCTAssertEqual(unwrapped["end_reason"] as String, "unanswered_check_in")
        XCTAssertEqual(unwrapped["check_in_interval"] as Int64, 1_800)
        XCTAssertEqual(unwrapped["check_ins_answered"] as Int64, 0)
        XCTAssertNil(unwrapped["subject_id"] as String?)
        XCTAssertNil(unwrapped["deleted_at"] as Int64?)
    }

    /// Regression test: GRDB 7 ignored our UUID strategy (declared as a property instead of the
    /// `databaseUUIDEncodingStrategy(for:)` method), so every UUID was silently stored as a 16-byte blob.
    func testEveryUUIDColumnIsStoredAsUppercaseText() throws {
        let f = try makeFixture()
        let subject = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 1)
        let activity = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Lecture", createdAt: 1)
        let session = Session(userId: f.user.id, categoryId: f.study.id, subjectId: subject.id, activityId: activity.id, startAt: 1, createdAt: 1)
        try f.db.writer.write { db in
            try subject.insert(db)
            try activity.insert(db)
            try session.insert(db)
        }
        let columns: [(table: String, column: String)] = [
            ("users", "id"),
            ("categories", "id"), ("categories", "user_id"),
            ("subcategories", "id"), ("subcategories", "user_id"), ("subcategories", "category_id"),
            ("sessions", "id"), ("sessions", "user_id"), ("sessions", "category_id"),
            ("sessions", "subject_id"), ("sessions", "activity_id"),
        ]
        try f.db.writer.read { db in
            for (table, column) in columns {
                let types = try String.fetchAll(db, sql: "SELECT DISTINCT typeof(\(column)) FROM \(table)")
                XCTAssertEqual(types, ["text"], "\(table).\(column) must be stored as text")
                let values = try String.fetchAll(db, sql: "SELECT \(column) FROM \(table)")
                for value in values {
                    XCTAssertEqual(value, value.uppercased(), "\(table).\(column) must be uppercase")
                    XCTAssertEqual(value.count, 36, "\(table).\(column) must be a 36-character UUID string")
                }
            }
        }
    }

    func testFetchingByUUIDKeyFindsTheRow() throws {
        let f = try makeFixture()
        let session = Session(userId: f.user.id, categoryId: f.study.id, startAt: 1, createdAt: 1)
        try f.db.writer.write { try session.insert($0) }
        let found = try f.db.writer.read { db in try Session.fetchOne(db, key: session.id) }
        XCTAssertEqual(found, session)
        let missing = try f.db.writer.read { db in try Session.fetchOne(db, key: UUID()) }
        XCTAssertNil(missing)
    }

    func testSubcategoryKindIsStoredAsPlainText() throws {
        let f = try makeFixture()
        let a = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Physics", createdAt: 1)
        let b = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Test", createdAt: 1)
        try f.db.writer.write { db in
            try a.insert(db)
            try b.insert(db)
        }
        let kinds = try f.db.writer.read { db in
            try String.fetchAll(db, sql: "SELECT kind FROM subcategories ORDER BY name")
        }
        XCTAssertEqual(kinds, ["subject", "activity"])
    }

    func testUserSettingsDefaultToEmptyJSONObject() throws {
        let f = try makeFixture()
        XCTAssertEqual(f.user.settings, "{}")
    }

    func testUpdatingARecordPersistsChanges() throws {
        let f = try makeFixture()
        var s = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, createdAt: 100)
        try f.db.writer.write { try s.insert($0) }
        s.endAt = 700
        s.endReason = .manual
        s.note = "Done"
        s.updatedAt = 700
        try f.db.writer.write { try s.update($0) }
        XCTAssertEqual(try fetchSession(f, id: s.id), s)
    }
}
