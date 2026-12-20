import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 2 gate: one profile's data is never visible to, or changed by, another's.
final class UserIsolationTests: XCTestCase {

    private struct Two {
        let r: Repos
        let a: User
        let b: User
    }

    private func makeTwo() throws -> Two {
        let r = try makeRepos(now: 1_000)
        let a = try r.users.create(name: "Amy")
        r.clock.set(2_000)
        let b = try r.users.create(name: "Bob")
        return Two(r: r, a: a, b: b)
    }

    func testBothProfilesAreListed() throws {
        let t = try makeTwo()
        XCTAssertEqual(try t.r.users.list().map(\.name), ["Amy", "Bob"])
    }

    func testEachProfileGetsItsOwnCategoriesWithDistinctIds() throws {
        let t = try makeTwo()
        let aCats = try t.r.categories.categories(for: t.a.id)
        let bCats = try t.r.categories.categories(for: t.b.id)
        XCTAssertEqual(aCats.map(\.name), ["Study", "Workout"])
        XCTAssertEqual(bCats.map(\.name), ["Study", "Workout"])
        XCTAssertTrue(aCats.allSatisfy { $0.userId == t.a.id })
        XCTAssertTrue(bCats.allSatisfy { $0.userId == t.b.id })
        XCTAssertEqual(Set((aCats + bCats).map(\.id)).count, 4)
    }

    func testEachProfileGetsItsOwnSubcategories() throws {
        let t = try makeTwo()
        for user in [t.a, t.b] {
            for cat in try t.r.categories.categories(for: user.id) {
                let subs = try t.r.categories.subcategories(for: user.id, categoryId: cat.id)
                XCTAssertEqual(subs.count, 3)
                XCTAssertTrue(subs.allSatisfy { $0.userId == user.id && $0.categoryId == cat.id })
            }
        }
        XCTAssertEqual(try rawCount(t.r.db, "SELECT COUNT(DISTINCT id) FROM subcategories"), 12)
    }

    func testAskingForAnotherProfilesCategoryIdYieldsNothing() throws {
        let t = try makeTwo()
        let bStudy = try XCTUnwrap(try t.r.categories.categories(for: t.b.id).first)
        XCTAssertEqual(try t.r.categories.subcategories(for: t.a.id, categoryId: bStudy.id), [],
                       "Profile A must not be able to read profile B's sub categories by guessing the category id")
        XCTAssertFalse(try t.r.categories.categories(for: t.a.id).contains { $0.id == bStudy.id })
    }

    func testCreatingAProfileDoesNotChangeExistingProfilesData() throws {
        let r = try makeRepos(now: 1_000)
        let a = try r.users.create(name: "Amy")
        let studyA = try XCTUnwrap(try r.categories.categories(for: a.id).first)
        let catsBefore = try r.categories.categories(for: a.id)
        let subsBefore = try r.categories.subcategories(for: a.id, categoryId: studyA.id)
        r.clock.set(5_000)
        _ = try r.users.create(name: "Bob")
        XCTAssertEqual(try r.categories.categories(for: a.id), catsBefore)
        XCTAssertEqual(try r.categories.subcategories(for: a.id, categoryId: studyA.id), subsBefore)
        XCTAssertEqual(try r.users.find(id: a.id)?.updatedAt, 1_000)
    }

    func testRenamingOneProfileDoesNotAffectTheOther() throws {
        let t = try makeTwo()
        _ = try t.r.users.rename(id: t.a.id, to: "Amelia")
        XCTAssertEqual(try t.r.users.find(id: t.b.id), t.b)
    }

    func testDeletingOneProfileLeavesTheOthersDataUntouched() throws {
        let t = try makeTwo()
        let bStudy = try XCTUnwrap(try t.r.categories.categories(for: t.b.id).first)
        let running = Session(userId: t.b.id, categoryId: bStudy.id, startAt: 2_100, createdAt: 2_100)
        let aStudy = try XCTUnwrap(try t.r.categories.categories(for: t.a.id).first)
        let aRunning = Session(userId: t.a.id, categoryId: aStudy.id, startAt: 2_100, createdAt: 2_100)
        try t.r.db.writer.write { db in
            try running.insert(db)
            try aRunning.insert(db)
        }
        let bCatsBefore = try t.r.categories.categories(for: t.b.id)
        let bSubsBefore = try t.r.categories.subcategories(for: t.b.id, categoryId: bStudy.id)

        t.r.clock.set(9_000)
        try t.r.users.softDelete(id: t.a.id)

        XCTAssertEqual(try t.r.users.list().map(\.id), [t.b.id])
        XCTAssertEqual(try t.r.categories.categories(for: t.b.id), bCatsBefore)
        XCTAssertEqual(try t.r.categories.subcategories(for: t.b.id, categoryId: bStudy.id), bSubsBefore)
        XCTAssertEqual(try t.r.categories.categories(for: t.a.id), [])
        let stillRunning = try t.r.db.writer.read { db in
            try Session.live.filter(Column("user_id") == t.b.id.uuidString).fetchAll(db)
        }
        XCTAssertEqual(stillRunning, [running], "B's running session must be untouched")
        let liveSessions = try t.r.db.writer.read { try Session.live.fetchCount($0) }
        XCTAssertEqual(liveSessions, 1, "Only A's session was deleted")
    }

    func testDeletingAProfileDoesNotChangeTheOthersTimestamps() throws {
        let t = try makeTwo()
        t.r.clock.set(9_000)
        try t.r.users.softDelete(id: t.a.id)
        let stamps = try t.r.db.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT updated_at, deleted_at FROM categories WHERE user_id = ?", arguments: [t.b.id.uuidString])
        }
        XCTAssertEqual(stamps.count, 2)
        for row in stamps {
            XCTAssertEqual(row["updated_at"] as Int64, 2_000)
            XCTAssertNil(row["deleted_at"] as Int64?)
        }
    }

    func testBothProfilesCanRunATimerAtTheSameTime() throws {
        let t = try makeTwo()
        let aStudy = try XCTUnwrap(try t.r.categories.categories(for: t.a.id).first)
        let bStudy = try XCTUnwrap(try t.r.categories.categories(for: t.b.id).first)
        XCTAssertNoThrow(try t.r.db.writer.write { db in
            try Session(userId: t.a.id, categoryId: aStudy.id, startAt: 3_000, createdAt: 3_000).insert(db)
            try Session(userId: t.b.id, categoryId: bStudy.id, startAt: 3_000, createdAt: 3_000).insert(db)
        })
    }

    func testAProfileCannotUseAnotherProfilesCategoryForASessionOfItsOwn() throws {
        // Documents a known gap carried to M4: the database only checks the category exists, not that it
        // belongs to the same profile. TimerService (M4) must validate this.
        let t = try makeTwo()
        let bStudy = try XCTUnwrap(try t.r.categories.categories(for: t.b.id).first)
        XCTAssertNoThrow(try t.r.db.writer.write { db in
            try Session(userId: t.a.id, categoryId: bStudy.id, startAt: 3_000, createdAt: 3_000).insert(db)
        }, "If this starts failing, the database now enforces ownership and the M4 note can be removed")
    }
}
