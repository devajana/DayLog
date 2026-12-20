import XCTest
import GRDB
@testable import DayLogCore

/// Every rule the database itself enforces, so bugs elsewhere cannot corrupt data.
final class ConstraintTests: XCTestCase {

    // MARK: Session time rules

    func testEndBeforeStartIsRejected() throws {
        let f = try makeFixture()
        let bad = Session(userId: f.user.id, categoryId: f.study.id, startAt: 200, endAt: 100, endReason: .manual, createdAt: 200)
        XCTAssertConstraintViolation(try f.db.writer.write { try bad.insert($0) })
    }

    func testEndEqualToStartIsAllowed() throws {
        let f = try makeFixture()
        let ok = Session(userId: f.user.id, categoryId: f.study.id, startAt: 200, endAt: 200, endReason: .manual, createdAt: 200)
        XCTAssertNoThrow(try f.db.writer.write { try ok.insert($0) })
    }

    func testEndReasonWhileRunningIsRejected() throws {
        let f = try makeFixture()
        let bad = Session(userId: f.user.id, categoryId: f.study.id, startAt: 200, endAt: nil, endReason: .manual, createdAt: 200)
        XCTAssertConstraintViolation(try f.db.writer.write { try bad.insert($0) })
    }

    func testEndedSessionWithoutReasonIsRejected() throws {
        let f = try makeFixture()
        let bad = Session(userId: f.user.id, categoryId: f.study.id, startAt: 200, endAt: 300, endReason: nil, createdAt: 200)
        XCTAssertConstraintViolation(try f.db.writer.write { try bad.insert($0) })
    }

    func testBothEndReasonsAreAccepted() throws {
        let f = try makeFixture()
        let manual = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, endAt: 200, endReason: .manual, createdAt: 100)
        let auto = Session(userId: f.user.id, categoryId: f.study.id, startAt: 300, endAt: 400, endReason: .unansweredCheckIn, createdAt: 300)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try manual.insert(db)
            try auto.insert(db)
        })
    }

    func testUnknownEndReasonValueIsRejected() throws {
        let f = try makeFixture()
        XCTAssertConstraintViolation(try f.db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO sessions (id, user_id, category_id, start_at, end_at, end_reason, created_at, updated_at)
                VALUES (?, ?, ?, 100, 200, 'bogus', 100, 100)
                """, arguments: [UUID().uuidString, f.user.id.uuidString, f.study.id.uuidString])
        })
    }

    // MARK: One running session per user

    func testSecondRunningSessionForSameUserIsRejected() throws {
        let f = try makeFixture()
        let first = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, createdAt: 100)
        let second = Session(userId: f.user.id, categoryId: f.workout.id, startAt: 200, createdAt: 200)
        try f.db.writer.write { try first.insert($0) }
        XCTAssertConstraintViolation(try f.db.writer.write { try second.insert($0) })
    }

    func testRunningSessionsForDifferentUsersAreAllowed() throws {
        let f = try makeFixture()
        let other = User(name: "Second", createdAt: 1)
        let otherCategory = Category(userId: other.id, name: "Study", color: "#000000", createdAt: 1)
        let mine = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, createdAt: 100)
        let theirs = Session(userId: other.id, categoryId: otherCategory.id, startAt: 100, createdAt: 100)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try other.insert(db)
            try otherCategory.insert(db)
            try mine.insert(db)
            try theirs.insert(db)
        })
    }

    func testEndedSessionDoesNotBlockANewRunningSession() throws {
        let f = try makeFixture()
        let ended = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, endAt: 200, endReason: .manual, createdAt: 100)
        let running = Session(userId: f.user.id, categoryId: f.study.id, startAt: 300, createdAt: 300)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try ended.insert(db)
            try running.insert(db)
        })
    }

    func testSoftDeletedRunningSessionDoesNotBlockANewRunningSession() throws {
        let f = try makeFixture()
        var old = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, createdAt: 100)
        let fresh = Session(userId: f.user.id, categoryId: f.workout.id, startAt: 300, createdAt: 300)
        try f.db.writer.write { db in
            try old.insert(db)
            try old.softDelete(db, at: 250)
        }
        XCTAssertNoThrow(try f.db.writer.write { try fresh.insert($0) })
    }

    func testStoppingTheRunningSessionAllowsStartingAnother() throws {
        let f = try makeFixture()
        var first = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, createdAt: 100)
        let second = Session(userId: f.user.id, categoryId: f.workout.id, startAt: 200, createdAt: 200)
        try f.db.writer.write { try first.insert($0) }
        first.endAt = 200
        first.endReason = .manual
        try f.db.writer.write { try first.update($0) }
        XCTAssertNoThrow(try f.db.writer.write { try second.insert($0) })
    }

    // MARK: Category names

    func testDuplicateCategoryNameForSameUserIsRejected() throws {
        let f = try makeFixture()
        let dup = Category(userId: f.user.id, name: "Study", color: "#111111", createdAt: 5)
        XCTAssertConstraintViolation(try f.db.writer.write { try dup.insert($0) })
    }

    func testSameCategoryNameForDifferentUsersIsAllowed() throws {
        let f = try makeFixture()
        let other = User(name: "Second", createdAt: 1)
        let theirs = Category(userId: other.id, name: "Study", color: "#111111", createdAt: 5)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try other.insert(db)
            try theirs.insert(db)
        })
    }

    func testCategoryNameCanBeReusedAfterSoftDelete() throws {
        let f = try makeFixture()
        var old = f.study
        let replacement = Category(userId: f.user.id, name: "Study", color: "#222222", createdAt: 9)
        try f.db.writer.write { try old.softDelete($0, at: 8) }
        XCTAssertNoThrow(try f.db.writer.write { try replacement.insert($0) })
    }

    // MARK: Sub categories

    func testDuplicateSubcategoryIsRejected() throws {
        let f = try makeFixture()
        let a = Subcategory(userId: f.user.id, categoryId: f.workout.id, kind: .activity, name: "Run", createdAt: 5)
        let b = Subcategory(userId: f.user.id, categoryId: f.workout.id, kind: .activity, name: "Run", createdAt: 6)
        try f.db.writer.write { try a.insert($0) }
        XCTAssertConstraintViolation(try f.db.writer.write { try b.insert($0) })
    }

    func testSameNameWithDifferentKindIsAllowed() throws {
        let f = try makeFixture()
        let subject = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Test", createdAt: 5)
        let activity = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Test", createdAt: 5)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try subject.insert(db)
            try activity.insert(db)
        })
    }

    func testSameSubcategoryNameInDifferentCategoriesIsAllowed() throws {
        let f = try makeFixture()
        let a = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Walk", createdAt: 5)
        let b = Subcategory(userId: f.user.id, categoryId: f.workout.id, kind: .activity, name: "Walk", createdAt: 5)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try a.insert(db)
            try b.insert(db)
        })
    }

    func testSubcategoryNameCanBeReusedAfterSoftDelete() throws {
        let f = try makeFixture()
        var old = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 5)
        let again = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 9)
        try f.db.writer.write { db in
            try old.insert(db)
            try old.softDelete(db, at: 8)
        }
        XCTAssertNoThrow(try f.db.writer.write { try again.insert($0) })
    }

    func testInvalidSubcategoryKindIsRejected() throws {
        let f = try makeFixture()
        XCTAssertConstraintViolation(try f.db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO subcategories (id, user_id, category_id, kind, name, sort_order, created_at, updated_at)
                VALUES (?, ?, ?, 'bogus', 'X', 0, 1, 1)
                """, arguments: [UUID().uuidString, f.user.id.uuidString, f.study.id.uuidString])
        })
    }

    // MARK: Foreign keys

    func testCategoryWithUnknownUserIsRejected() throws {
        let f = try makeFixture()
        let orphan = Category(userId: UUID(), name: "Orphan", color: "#000000", createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try orphan.insert($0) })
    }

    func testSubcategoryWithUnknownCategoryIsRejected() throws {
        let f = try makeFixture()
        let orphan = Subcategory(userId: f.user.id, categoryId: UUID(), kind: .activity, name: "X", createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try orphan.insert($0) })
    }

    func testSessionWithUnknownCategoryIsRejected() throws {
        let f = try makeFixture()
        let orphan = Session(userId: f.user.id, categoryId: UUID(), startAt: 1, createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try orphan.insert($0) })
    }

    func testSessionWithUnknownUserIsRejected() throws {
        let f = try makeFixture()
        let orphan = Session(userId: UUID(), categoryId: f.study.id, startAt: 1, createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try orphan.insert($0) })
    }

    func testSessionWithUnknownSubjectOrActivityIsRejected() throws {
        let f = try makeFixture()
        let badSubject = Session(userId: f.user.id, categoryId: f.study.id, subjectId: UUID(), startAt: 1, createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try badSubject.insert($0) })
        let badActivity = Session(userId: f.user.id, categoryId: f.study.id, activityId: UUID(), startAt: 1, createdAt: 1)
        XCTAssertConstraintViolation(try f.db.writer.write { try badActivity.insert($0) })
    }

    func testSessionWithValidSubjectAndActivityIsAccepted() throws {
        let f = try makeFixture()
        let subject = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 1)
        let activity = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .activity, name: "Lecture", createdAt: 1)
        let session = Session(userId: f.user.id, categoryId: f.study.id, subjectId: subject.id, activityId: activity.id, startAt: 1, createdAt: 1)
        XCTAssertNoThrow(try f.db.writer.write { db in
            try subject.insert(db)
            try activity.insert(db)
            try session.insert(db)
        })
    }

    // MARK: Required values

    func testMissingRequiredColumnsAreRejected() throws {
        let f = try makeFixture()
        // categories.color is NOT NULL
        XCTAssertConstraintViolation(try f.db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO categories (id, user_id, name, created_at, updated_at)
                VALUES (?, ?, 'NoColor', 1, 1)
                """, arguments: [UUID().uuidString, f.user.id.uuidString])
        })
    }

    func testFailedInsertInsideATransactionRollsEverythingBack() throws {
        let f = try makeFixture()
        let good = Session(userId: f.user.id, categoryId: f.study.id, startAt: 1, endAt: 2, endReason: .manual, createdAt: 1)
        let bad = Session(userId: f.user.id, categoryId: f.study.id, startAt: 5, endAt: 3, endReason: .manual, createdAt: 5)
        XCTAssertThrowsError(try f.db.writer.write { db in
            try good.insert(db)
            try bad.insert(db)
        })
        let count = try f.db.writer.read { try Session.fetchCount($0) }
        XCTAssertEqual(count, 0, "The earlier insert in the same transaction must be rolled back")
    }
}
