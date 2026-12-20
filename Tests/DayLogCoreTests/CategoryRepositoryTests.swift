import XCTest
import GRDB
@testable import DayLogCore

final class CategoryRepositoryTests: XCTestCase {

    private func setUpUser(_ r: Repos) throws -> (user: User, study: Category, workout: Category) {
        let user = try r.users.create(name: "Prak")
        let cats = try r.categories.categories(for: user.id)
        return (user, try XCTUnwrap(cats.first { $0.name == "Study" }), try XCTUnwrap(cats.first { $0.name == "Workout" }))
    }

    func testArchivedCategoriesAreHiddenUnlessRequested() throws {
        let r = try makeRepos()
        let (user, _, workout) = try setUpUser(r)
        try r.db.writer.write { db in
            try db.execute(sql: "UPDATE categories SET archived_at = 5 WHERE id = ?", arguments: [workout.id.uuidString])
        }
        XCTAssertEqual(try r.categories.categories(for: user.id).map(\.name), ["Study"])
        XCTAssertEqual(try r.categories.categories(for: user.id, includeArchived: true).map(\.name), ["Study", "Workout"])
    }

    func testSoftDeletedCategoriesNeverAppear() throws {
        let r = try makeRepos()
        let (user, _, workout) = try setUpUser(r)
        var doomed = workout
        try r.db.writer.write { try doomed.softDelete($0, at: 5) }
        XCTAssertEqual(try r.categories.categories(for: user.id).map(\.name), ["Study"])
        XCTAssertEqual(try r.categories.categories(for: user.id, includeArchived: true).map(\.name), ["Study"])
    }

    func testCategoriesAreOrderedBySortOrderThenName() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Prak")
        // Two extra categories that tie with Study (sort 0): "Art" sorts before "Study", "Zoo" after.
        let art = Category(userId: user.id, name: "Art", color: "#000000", sortOrder: 0, createdAt: 1)
        let zoo = Category(userId: user.id, name: "Zoo", color: "#000000", sortOrder: 0, createdAt: 1)
        try r.db.writer.write { db in
            try art.insert(db)
            try zoo.insert(db)
        }
        XCTAssertEqual(try r.categories.categories(for: user.id).map(\.name), ["Art", "Study", "Zoo", "Workout"])
    }

    func testSubcategoryKindFilter() throws {
        let r = try makeRepos()
        let (user, study, _) = try setUpUser(r)
        let subject = Subcategory(userId: user.id, categoryId: study.id, kind: .subject, name: "Calculus", createdAt: 1)
        try r.db.writer.write { try subject.insert($0) }
        XCTAssertEqual(try r.categories.subcategories(for: user.id, categoryId: study.id, kind: .subject).map(\.name), ["Calculus"])
        XCTAssertEqual(try r.categories.subcategories(for: user.id, categoryId: study.id, kind: .activity).count, 3)
        XCTAssertEqual(try r.categories.subcategories(for: user.id, categoryId: study.id).count, 4)
    }

    func testSubcategoriesAreOrderedBySortOrderThenName() throws {
        let r = try makeRepos()
        let (user, study, _) = try setUpUser(r)
        let b = Subcategory(userId: user.id, categoryId: study.id, kind: .subject, name: "Biology", createdAt: 1)
        let a = Subcategory(userId: user.id, categoryId: study.id, kind: .subject, name: "Algebra", createdAt: 1)
        try r.db.writer.write { db in
            try b.insert(db)
            try a.insert(db)
        }
        XCTAssertEqual(
            try r.categories.subcategories(for: user.id, categoryId: study.id, kind: .subject).map(\.name),
            ["Algebra", "Biology"]
        )
    }

    func testArchivedAndDeletedSubcategoriesAreHidden() throws {
        let r = try makeRepos()
        let (user, study, _) = try setUpUser(r)
        var lecture = try XCTUnwrap(try r.categories.subcategories(for: user.id, categoryId: study.id).first { $0.name == "Lecture" })
        try r.db.writer.write { db in
            try db.execute(sql: "UPDATE subcategories SET archived_at = 5 WHERE name = 'Test' AND category_id = ?", arguments: [study.id.uuidString])
            try lecture.softDelete(db, at: 6)
        }
        let visible = try r.categories.subcategories(for: user.id, categoryId: study.id).map(\.name)
        XCTAssertEqual(visible, ["Self-study"])
        let withArchived = try r.categories.subcategories(for: user.id, categoryId: study.id, includeArchived: true).map(\.name)
        XCTAssertEqual(withArchived, ["Self-study", "Test"], "Archived shows when requested; soft-deleted never does")
    }

    func testUnknownCategoryOrUserYieldsNothing() throws {
        let r = try makeRepos()
        let (user, _, _) = try setUpUser(r)
        XCTAssertEqual(try r.categories.subcategories(for: user.id, categoryId: UUID()), [])
        XCTAssertEqual(try r.categories.categories(for: UUID()), [])
    }
}
