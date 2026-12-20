import XCTest
import GRDB
@testable import DayLogCore

final class UserRepositoryTests: XCTestCase {

    // MARK: Create

    func testCreateReturnsTrimmedUserStampedWithClockTime() throws {
        let r = try makeRepos(now: 5_000)
        let user = try r.users.create(name: "  Prak \n")
        XCTAssertEqual(user.name, "Prak")
        XCTAssertEqual(user.createdAt, 5_000)
        XCTAssertEqual(user.updatedAt, 5_000)
        XCTAssertNil(user.deletedAt)
        XCTAssertEqual(user.settings, "{}")
        XCTAssertEqual(try r.users.find(id: user.id), user)
    }

    func testCreateSeedsStudyAndWorkoutInOrder() throws {
        let r = try makeRepos(now: 5_000)
        let user = try r.users.create(name: "Prak")
        let cats = try r.categories.categories(for: user.id)
        XCTAssertEqual(cats.map(\.name), ["Study", "Workout"])
        XCTAssertEqual(cats.map(\.color), ["#3340C4", "#E8742F"])
        XCTAssertEqual(cats.compactMap(\.icon), ["book.fill", "figure.run"])
        XCTAssertEqual(cats.map(\.sortOrder), [0, 1])
        XCTAssertTrue(cats.allSatisfy { $0.userId == user.id && $0.createdAt == 5_000 && $0.archivedAt == nil })
    }

    func testStudyDefaultsAreLectureSelfStudyTestAndNoSubjects() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Prak")
        let study = try XCTUnwrap(try r.categories.categories(for: user.id).first { $0.name == "Study" })
        let activities = try r.categories.subcategories(for: user.id, categoryId: study.id, kind: .activity)
        XCTAssertEqual(activities.map(\.name), ["Lecture", "Self-study", "Test"])
        XCTAssertEqual(activities.map(\.sortOrder), [0, 1, 2])
        let subjects = try r.categories.subcategories(for: user.id, categoryId: study.id, kind: .subject)
        XCTAssertTrue(subjects.isEmpty, "Subjects are personal, so none are seeded")
    }

    func testWorkoutDefaultsAreWalkRunStrengthTraining() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Prak")
        let workout = try XCTUnwrap(try r.categories.categories(for: user.id).first { $0.name == "Workout" })
        let all = try r.categories.subcategories(for: user.id, categoryId: workout.id)
        XCTAssertEqual(all.map(\.name), ["Walk", "Run", "Strength training"])
        XCTAssertTrue(all.allSatisfy { $0.kind == .activity })
    }

    func testSeededDataMatchesTheDefaultDataDefinition() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Prak")
        let cats = try r.categories.categories(for: user.id)
        XCTAssertEqual(cats.count, DefaultData.categories.count)
        for (cat, spec) in zip(cats, DefaultData.categories) {
            XCTAssertEqual(cat.name, spec.name)
            XCTAssertEqual(cat.color, spec.color)
            XCTAssertEqual(cat.icon, spec.icon)
            XCTAssertEqual(cat.sortOrder, spec.sortOrder)
            let subs = try r.categories.subcategories(for: user.id, categoryId: cat.id)
            XCTAssertEqual(subs.map(\.name), spec.activities)
        }
    }

    func testCreateAddsExactlyOneUserTwoCategoriesSixSubcategoriesAndNoSessions() throws {
        let r = try makeRepos()
        _ = try r.users.create(name: "Prak")
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM users"), 1)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories"), 2)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM subcategories"), 6)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM sessions"), 0)
    }

    func testCreateIsAtomicWhenSeedingFailsPartWayThrough() throws {
        let r = try makeRepos()
        // Break the last seeding step: categories get inserted, then sub categories fail.
        try r.db.writer.write { try $0.execute(sql: "DROP TABLE subcategories") }
        XCTAssertThrowsError(try r.users.create(name: "Prak")) { error in
            XCTAssertFalse(error is UserError, "Expected the underlying database error, got \(error)")
        }
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM users"), 0, "The user row must be rolled back")
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories"), 0, "Seeded categories must be rolled back")
    }

    // MARK: Name validation

    func testEmptyOrWhitespaceNamesAreRejectedAndCreateNothing() throws {
        let r = try makeRepos()
        for name in ["", "   ", "\n\t ", "\u{00A0}"] {
            XCTAssertThrowsUserError(try r.users.create(name: name), .emptyName)
        }
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM users"), 0)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories"), 0)
    }

    func testNameLengthLimitIsFortyCharacters() throws {
        let r = try makeRepos()
        let ok = String(repeating: "a", count: 40)
        XCTAssertEqual(try r.users.create(name: ok).name, ok)
        XCTAssertThrowsUserError(try r.users.create(name: ok + "b"), .nameTooLong(max: 40))
    }

    func testNameLengthCountsCharactersNotBytes() throws {
        let r = try makeRepos()
        let fortyEmoji = String(repeating: "😀", count: 40)
        XCTAssertEqual(try r.users.create(name: fortyEmoji).name, fortyEmoji)
        XCTAssertThrowsUserError(try r.users.create(name: fortyEmoji + "😀"), .nameTooLong(max: 40))
    }

    func testUnicodeNamesRoundTrip() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Zoë 🙂 李")
        XCTAssertEqual(try r.users.find(id: user.id)?.name, "Zoë 🙂 李")
    }

    func testInnerWhitespaceIsKept() throws {
        let r = try makeRepos()
        XCTAssertEqual(try r.users.create(name: " Mary Ann ").name, "Mary Ann")
    }

    func testLengthIsMeasuredAfterTrimming() throws {
        let r = try makeRepos()
        let padded = "  " + String(repeating: "a", count: 40) + "  "
        XCTAssertNoThrow(try r.users.create(name: padded))
    }

    // MARK: Duplicate names

    func testDuplicateNameIsRejectedAndLeavesNoPartialData() throws {
        let r = try makeRepos()
        _ = try r.users.create(name: "Prak")
        XCTAssertThrowsUserError(try r.users.create(name: "Prak"), .duplicateName("Prak"))
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM users"), 1)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories"), 2, "The failed attempt must not leave categories behind")
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM subcategories"), 6)
    }

    func testDuplicateCheckIgnoresCaseAndSurroundingSpaces() throws {
        let r = try makeRepos()
        _ = try r.users.create(name: "Prak")
        XCTAssertThrowsUserError(try r.users.create(name: "prak"), .duplicateName("prak"))
        XCTAssertThrowsUserError(try r.users.create(name: "  PRAK  "), .duplicateName("PRAK"))
    }

    func testDifferentNamesAreAllowed() throws {
        let r = try makeRepos()
        _ = try r.users.create(name: "Prak")
        XCTAssertNoThrow(try r.users.create(name: "Prakruthi"))
        XCTAssertEqual(try r.users.list().count, 2)
    }

    func testDeletedProfileFreesItsName() throws {
        let r = try makeRepos()
        let first = try r.users.create(name: "Prak")
        try r.users.softDelete(id: first.id)
        let second = try r.users.create(name: "Prak")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(try r.users.list().map(\.id), [second.id])
    }

    // MARK: List and find

    func testListIsOldestFirstThenByName() throws {
        let r = try makeRepos(now: 1_000)
        _ = try r.users.create(name: "Zed")
        _ = try r.users.create(name: "Amy")   // same second as Zed: ordered by name
        r.clock.set(2_000)
        _ = try r.users.create(name: "Mid")
        XCTAssertEqual(try r.users.list().map(\.name), ["Amy", "Zed", "Mid"])
    }

    func testListIsEmptyForAFreshDatabase() throws {
        XCTAssertEqual(try makeRepos().users.list(), [])
    }

    func testListAndFindExcludeDeletedProfiles() throws {
        let r = try makeRepos()
        let keep = try r.users.create(name: "Keep")
        let drop = try r.users.create(name: "Drop")
        try r.users.softDelete(id: drop.id)
        XCTAssertEqual(try r.users.list().map(\.id), [keep.id])
        XCTAssertNil(try r.users.find(id: drop.id))
        XCTAssertEqual(try r.users.find(id: keep.id), keep)
    }

    func testFindUnknownIdReturnsNil() throws {
        XCTAssertNil(try makeRepos().users.find(id: UUID()))
    }

    // MARK: Rename

    func testRenameUpdatesNameAndUpdatedAtButNotCreatedAt() throws {
        let r = try makeRepos(now: 1_000)
        let user = try r.users.create(name: "Prak")
        r.clock.set(4_000)
        let renamed = try r.users.rename(id: user.id, to: "  Prakruthi ")
        XCTAssertEqual(renamed.name, "Prakruthi")
        XCTAssertEqual(renamed.updatedAt, 4_000)
        XCTAssertEqual(renamed.createdAt, 1_000)
        XCTAssertEqual(try r.users.find(id: user.id), renamed)
    }

    func testRenameDoesNotTouchTheProfilesCategories() throws {
        let r = try makeRepos(now: 1_000)
        let user = try r.users.create(name: "Prak")
        let before = try r.categories.categories(for: user.id)
        r.clock.set(4_000)
        _ = try r.users.rename(id: user.id, to: "Other")
        XCTAssertEqual(try r.categories.categories(for: user.id), before)
    }

    func testRenameToOwnNameWithDifferentCaseIsAllowed() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "prak")
        XCTAssertEqual(try r.users.rename(id: user.id, to: "PRAK").name, "PRAK")
        XCTAssertEqual(try r.users.rename(id: user.id, to: "PRAK").name, "PRAK", "Renaming to the identical name is a no-op, not an error")
    }

    func testRenameToAnotherProfilesNameIsRejectedAndChangesNothing() throws {
        let r = try makeRepos()
        let a = try r.users.create(name: "Amy")
        _ = try r.users.create(name: "Bob")
        XCTAssertThrowsUserError(try r.users.rename(id: a.id, to: "bob"), .duplicateName("bob"))
        XCTAssertEqual(try r.users.find(id: a.id)?.name, "Amy")
    }

    func testRenameValidatesTheName() throws {
        let r = try makeRepos()
        let user = try r.users.create(name: "Prak")
        XCTAssertThrowsUserError(try r.users.rename(id: user.id, to: "  "), .emptyName)
        XCTAssertThrowsUserError(try r.users.rename(id: user.id, to: String(repeating: "x", count: 41)), .nameTooLong(max: 40))
    }

    func testRenameUnknownOrDeletedProfileIsNotFound() throws {
        let r = try makeRepos()
        XCTAssertThrowsUserError(try r.users.rename(id: UUID(), to: "X"), .notFound)
        let user = try r.users.create(name: "Prak")
        try r.users.softDelete(id: user.id)
        XCTAssertThrowsUserError(try r.users.rename(id: user.id, to: "X"), .notFound)
    }

    // MARK: Soft delete

    func testSoftDeleteCascadesToEverythingTheProfileOwnsAndKeepsRows() throws {
        let r = try makeRepos(now: 1_000)
        let user = try r.users.create(name: "Prak")
        let study = try XCTUnwrap(try r.categories.categories(for: user.id).first)
        let subject = Subcategory(userId: user.id, categoryId: study.id, kind: .subject, name: "Calculus", createdAt: 1_000)
        let ended = Session(userId: user.id, categoryId: study.id, subjectId: subject.id, startAt: 1_100, endAt: 1_200, endReason: .manual, createdAt: 1_100)
        let running = Session(userId: user.id, categoryId: study.id, startAt: 1_300, createdAt: 1_300)
        try r.db.writer.write { db in
            try subject.insert(db)
            try ended.insert(db)
            try running.insert(db)
        }

        r.clock.set(9_000)
        try r.users.softDelete(id: user.id)

        try r.db.writer.read { db in
            XCTAssertEqual(try User.live.fetchCount(db), 0)
            XCTAssertEqual(try Category.live.fetchCount(db), 0)
            XCTAssertEqual(try Subcategory.live.fetchCount(db), 0)
            XCTAssertEqual(try Session.live.fetchCount(db), 0)

            // Nothing was physically removed.
            XCTAssertEqual(try User.fetchCount(db), 1)
            XCTAssertEqual(try Category.fetchCount(db), 2)
            XCTAssertEqual(try Subcategory.fetchCount(db), 7)
            XCTAssertEqual(try Session.fetchCount(db), 2)

            for table in ["users", "categories", "subcategories", "sessions"] {
                for row in try Row.fetchAll(db, sql: "SELECT deleted_at, updated_at FROM \(table)") {
                    // Read as optionals: a missing stamp must fail the assertion, not crash the test run.
                    XCTAssertEqual(row["deleted_at"] as Int64?, 9_000, "\(table).deleted_at")
                    XCTAssertEqual(row["updated_at"] as Int64?, 9_000, "\(table).updated_at")
                }
            }
        }
    }

    func testSoftDeleteKeepsTheOriginalTimestampOfRowsDeletedEarlier() throws {
        let r = try makeRepos(now: 1_000)
        let user = try r.users.create(name: "Prak")
        let study = try XCTUnwrap(try r.categories.categories(for: user.id).first)
        var old = Subcategory(userId: user.id, categoryId: study.id, kind: .subject, name: "Old subject", createdAt: 1_000)
        try r.db.writer.write { db in
            try old.insert(db)
            try old.softDelete(db, at: 500)
        }
        r.clock.set(9_000)
        try r.users.softDelete(id: user.id)
        let stamp = try r.db.writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT deleted_at FROM subcategories WHERE name = 'Old subject'")
        }
        XCTAssertEqual(stamp, 500)
    }

    func testSoftDeleteUnknownOrAlreadyDeletedProfileIsNotFound() throws {
        let r = try makeRepos()
        XCTAssertThrowsUserError(try r.users.softDelete(id: UUID()), .notFound)
        let user = try r.users.create(name: "Prak")
        try r.users.softDelete(id: user.id)
        XCTAssertThrowsUserError(try r.users.softDelete(id: user.id), .notFound)
    }

    func testUserErrorsHaveReadableDescriptions() {
        XCTAssertEqual(UserError.emptyName.errorDescription, "Please enter a name.")
        XCTAssertEqual(UserError.nameTooLong(max: 40).errorDescription, "Names can be at most 40 characters.")
        XCTAssertEqual(UserError.duplicateName("Prak").errorDescription, "There is already a profile called \u{201C}Prak\u{201D}.")
        XCTAssertEqual(UserError.notFound.errorDescription, "That profile no longer exists.")
    }
}
