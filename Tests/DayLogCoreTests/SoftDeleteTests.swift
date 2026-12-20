import XCTest
import GRDB
@testable import DayLogCore

final class SoftDeleteTests: XCTestCase {

    func testLiveExcludesSoftDeletedSessions() throws {
        let f = try makeFixture()
        let keep = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, endAt: 200, endReason: .manual, createdAt: 100)
        var drop = Session(userId: f.user.id, categoryId: f.study.id, startAt: 300, endAt: 400, endReason: .manual, createdAt: 300)
        try f.db.writer.write { db in
            try keep.insert(db)
            try drop.insert(db)
            try drop.softDelete(db, at: 500)
        }
        let live = try f.db.writer.read { try Session.live.fetchAll($0) }
        XCTAssertEqual(live.map(\.id), [keep.id])
    }

    func testLiveExcludesSoftDeletedCategoriesSubcategoriesAndUsers() throws {
        let f = try makeFixture()
        var sub = Subcategory(userId: f.user.id, categoryId: f.study.id, kind: .subject, name: "Calculus", createdAt: 5)
        var category = f.workout
        var extraUser = User(name: "Second", createdAt: 1)
        try f.db.writer.write { db in
            try sub.insert(db)
            try extraUser.insert(db)
            try sub.softDelete(db, at: 10)
            try category.softDelete(db, at: 10)
            try extraUser.softDelete(db, at: 10)
        }
        try f.db.writer.read { db in
            XCTAssertEqual(try Subcategory.live.fetchCount(db), 0)
            XCTAssertEqual(try Category.live.fetchAll(db).map(\.name), ["Study"])
            XCTAssertEqual(try User.live.fetchAll(db).map(\.name), ["Prak"])
        }
    }

    func testSoftDeleteKeepsTheRowInTheTable() throws {
        let f = try makeFixture()
        var s = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, endAt: 200, endReason: .manual, createdAt: 100)
        try f.db.writer.write { db in
            try s.insert(db)
            try s.softDelete(db, at: 300)
        }
        let total = try f.db.writer.read { try Session.fetchCount($0) }
        XCTAssertEqual(total, 1, "Soft delete must not physically remove the row")
    }

    func testSoftDeleteStampsDeletedAtAndUpdatedAtButNotCreatedAt() throws {
        let f = try makeFixture()
        var s = Session(userId: f.user.id, categoryId: f.study.id, startAt: 100, endAt: 200, endReason: .manual, createdAt: 100)
        try f.db.writer.write { db in
            try s.insert(db)
            try s.softDelete(db, at: 5_000)
        }
        let stored = try f.db.writer.read { db in
            try Session.filter(Column("id") == s.id.uuidString).fetchOne(db)
        }
        XCTAssertEqual(stored?.deletedAt, 5_000)
        XCTAssertEqual(stored?.updatedAt, 5_000)
        XCTAssertEqual(stored?.createdAt, 100)
    }

    func testLiveCountsOnlyUndeletedRowsAcrossManyRecords() throws {
        let f = try makeFixture()
        try f.db.writer.write { db in
            for i in 0..<10 {
                var s = Session(
                    userId: f.user.id, categoryId: f.study.id,
                    startAt: Int64(i * 1_000), endAt: Int64(i * 1_000 + 500), endReason: .manual,
                    createdAt: Int64(i * 1_000)
                )
                try s.insert(db)
                if i % 2 == 0 { try s.softDelete(db, at: 99_999) }
            }
        }
        let (live, total) = try f.db.writer.read { db in
            (try Session.live.fetchCount(db), try Session.fetchCount(db))
        }
        XCTAssertEqual(live, 5)
        XCTAssertEqual(total, 10)
    }
}
