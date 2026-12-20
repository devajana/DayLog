import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 3: adding, renaming, archiving, restoring, reordering and deleting categories.
final class CategoryManagementTests: XCTestCase {

    // MARK: Add

    func testAddCategoryAppendsAtTheEndWithCleanValues() throws {
        let r = try makeRepos(now: 500)
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "  Music ", color: "#9333ea", icon: " music.note ")
        XCTAssertEqual(music.name, "Music")
        XCTAssertEqual(music.color, "#9333EA", "colors are stored uppercase")
        XCTAssertEqual(music.icon, "music.note")
        XCTAssertEqual(music.sortOrder, 2, "after Study (0) and Workout (1)")
        XCTAssertEqual(music.createdAt, 500)
        XCTAssertEqual(music.updatedAt, 500)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Study", "Workout", "Music"])
    }

    func testAddCategoryWithBlankIconStoresNoIcon() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertNil(try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000", icon: "   ").icon)
        XCTAssertNil(try r.categories.addCategory(userId: p.user.id, name: "Art", color: "#000000", icon: nil).icon)
    }

    func testAddCategoryValidatesTheName() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(try r.categories.addCategory(userId: p.user.id, name: "  ", color: "#000000"), .emptyName)
        XCTAssertThrowsCategoryError(
            try r.categories.addCategory(userId: p.user.id, name: String(repeating: "x", count: 41), color: "#000000"),
            .nameTooLong(max: 40)
        )
        XCTAssertNoThrow(try r.categories.addCategory(userId: p.user.id, name: String(repeating: "x", count: 40), color: "#000000"))
    }

    func testAddCategoryRejectsDuplicatesIgnoringCase() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(try r.categories.addCategory(userId: p.user.id, name: "study", color: "#000000"), .duplicateName("study"))
        XCTAssertThrowsCategoryError(try r.categories.addCategory(userId: p.user.id, name: "WORKOUT", color: "#000000"), .duplicateName("WORKOUT"))
    }

    func testAddCategoryWithTheNameOfAnArchivedOneSaysToRestoreIt() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertThrowsCategoryError(
            try r.categories.addCategory(userId: p.user.id, name: "workout", color: "#000000"),
            .duplicateArchivedName("Workout")
        )
    }

    func testAddCategoryWithTheNameOfADeletedOneIsAllowed() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertNoThrow(try r.categories.addCategory(userId: p.user.id, name: "Workout", color: "#000000"))
    }

    func testTheSameCategoryNameIsFineForAnotherProfile() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        _ = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        XCTAssertNoThrow(try r.categories.addCategory(userId: other.user.id, name: "Music", color: "#000000"))
    }

    func testAddCategoryValidatesTheColor() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        for bad in ["", "#12345", "#1234567", "123456", "#GGGGGG", "#12 456", "#١٢٣٤٥٦"] {
            XCTAssertThrowsCategoryError(
                try r.categories.addCategory(userId: p.user.id, name: "Music", color: bad), .invalidColor(bad), "color \(bad)"
            )
        }
        XCTAssertEqual(try r.categories.addCategory(userId: p.user.id, name: "Music", color: " #abcdef ").color, "#ABCDEF")
    }

    func testAddCategoryForAnUnknownOrDeletedProfileFails() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(try r.categories.addCategory(userId: UUID(), name: "Music", color: "#000000"), .notFound)
        try r.users.softDelete(id: p.user.id)
        XCTAssertThrowsCategoryError(try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000"), .notFound)
    }

    func testDatabaseItselfRejectsCaseInsensitiveDuplicateCategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertConstraintViolation(try r.db.writer.write { db in
            try Category(userId: p.user.id, name: "STUDY", color: "#000000", createdAt: 1).insert(db)
        })
    }

    // MARK: Rename and appearance

    func testRenameCategoryBumpsUpdatedAt() throws {
        let r = try makeRepos(now: 100)
        let p = try seedProfile(r)
        r.clock.set(900)
        let renamed = try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: " Learning ")
        XCTAssertEqual(renamed.name, "Learning")
        XCTAssertEqual(renamed.updatedAt, 900)
        XCTAssertEqual(renamed.createdAt, 100)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Learning", "Workout"])
    }

    func testRenameCategoryToADifferentCaseOfItsOwnNameIsAllowed() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertEqual(try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "STUDY").name, "STUDY")
    }

    func testRenameCategoryRejectsAnotherCategorysName() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "workout"), .duplicateName("workout"))
        XCTAssertThrowsCategoryError(try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: ""), .emptyName)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Study", "Workout"], "unchanged after failures")
    }

    func testRenameKeepsSessionsPointingAtTheCategory() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let session = try insertSession(r, user: p.user, category: p.study)
        _ = try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "Learning")
        let stored = try r.db.writer.read { try Session.fetchOne($0, key: ["id": session.id.uuidString]) }
        XCTAssertEqual(stored?.categoryId, p.study.id)
    }

    func testUpdateAppearance() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        r.clock.set(20)
        let updated = try r.categories.updateCategoryAppearance(userId: p.user.id, id: p.study.id, color: "#dc2626", icon: "pencil")
        XCTAssertEqual(updated.color, "#DC2626")
        XCTAssertEqual(updated.icon, "pencil")
        XCTAssertEqual(updated.updatedAt, 20)
        XCTAssertNil(try r.categories.updateCategoryAppearance(userId: p.user.id, id: p.study.id, color: "#DC2626", icon: "").icon)
        XCTAssertThrowsCategoryError(
            try r.categories.updateCategoryAppearance(userId: p.user.id, id: p.study.id, color: "red", icon: nil), .invalidColor("red")
        )
    }

    // MARK: Archive and restore

    func testArchiveHidesTheCategoryButKeepsItAndItsHistory() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        let session = try insertSession(r, user: p.user, category: p.workout)
        r.clock.set(50)
        let archived = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertEqual(archived.archivedAt, 50)
        XCTAssertEqual(archived.updatedAt, 50)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Study"])
        XCTAssertEqual(try r.categories.categories(for: p.user.id, includeArchived: true).map(\.name), ["Study", "Workout"])
        let stored = try r.db.writer.read { try Session.fetchOne($0, key: ["id": session.id.uuidString]) }
        XCTAssertEqual(stored, session, "history is untouched")
    }

    func testArchivingTwiceKeepsTheFirstArchiveTime() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        r.clock.set(99)
        let again = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertEqual(again.archivedAt, 10)
        XCTAssertEqual(again.updatedAt, 10, "a no-op does not bump updated_at")
    }

    func testCannotArchiveACategoryWithARunningTimer() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        try insertSession(r, user: p.user, category: p.workout, end: nil)
        XCTAssertThrowsCategoryError(try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id), .timerRunning)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).count, 2)
        XCTAssertNoThrow(try r.categories.archiveCategory(userId: p.user.id, id: p.study.id), "other categories are fine")
    }

    func testAnotherProfilesRunningTimerDoesNotBlockArchiving() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        try insertSession(r, user: other.user, category: other.workout, end: nil)
        XCTAssertNoThrow(try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id))
    }

    func testRestorePutsTheCategoryBackAtTheEnd() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.study.id)
        r.clock.set(70)
        let restored = try r.categories.restoreCategory(userId: p.user.id, id: p.study.id)
        XCTAssertNil(restored.archivedAt)
        XCTAssertEqual(restored.updatedAt, 70)
        XCTAssertEqual(restored.sortOrder, music.sortOrder + 1)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Workout", "Music", "Study"])
    }

    func testRestoringAnActiveCategoryChangesNothing() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        r.clock.set(70)
        let same = try r.categories.restoreCategory(userId: p.user.id, id: p.study.id)
        XCTAssertEqual(same, p.study)
    }

    func testArchivedCategoryKeepsItsSubcategoriesForHistory() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.name),
                       ["Walk", "Run", "Strength training"])
    }

    // MARK: Reorder

    func testReorderCategories() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        r.clock.set(40)
        try r.categories.reorderCategories(userId: p.user.id, orderedIds: [music.id, p.study.id, p.workout.id])
        let after = try r.categories.categories(for: p.user.id)
        XCTAssertEqual(after.map(\.name), ["Music", "Study", "Workout"])
        XCTAssertEqual(after.map(\.sortOrder), [0, 1, 2])
        XCTAssertEqual(after.map(\.updatedAt), [40, 40, 40])
    }

    func testReorderOnlyTouchesRowsThatMoved() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        r.clock.set(40)
        try r.categories.reorderCategories(userId: p.user.id, orderedIds: [p.study.id, music.id, p.workout.id])
        let byName = Dictionary(uniqueKeysWithValues: try r.categories.categories(for: p.user.id).map { ($0.name, $0) })
        XCTAssertEqual(byName["Study"]?.updatedAt, 10, "Study stayed at position 0")
        XCTAssertEqual(byName["Music"]?.updatedAt, 40)
        XCTAssertEqual(byName["Workout"]?.updatedAt, 40)
    }

    func testReorderMustListExactlyTheActiveCategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let id = p.user.id
        XCTAssertThrowsCategoryError(try r.categories.reorderCategories(userId: id, orderedIds: [p.study.id]), .reorderMismatch)
        XCTAssertThrowsCategoryError(try r.categories.reorderCategories(userId: id, orderedIds: [p.study.id, p.study.id]), .reorderMismatch)
        XCTAssertThrowsCategoryError(try r.categories.reorderCategories(userId: id, orderedIds: [p.study.id, UUID()]), .reorderMismatch)
        XCTAssertThrowsCategoryError(
            try r.categories.reorderCategories(userId: id, orderedIds: [p.study.id, p.workout.id, UUID()]), .reorderMismatch
        )
        XCTAssertEqual(try r.categories.categories(for: id).map(\.name), ["Study", "Workout"], "nothing written")
    }

    func testReorderIgnoresArchivedCategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.study.id)
        try r.categories.reorderCategories(userId: p.user.id, orderedIds: [music.id, p.workout.id])
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Music", "Workout"])
        XCTAssertThrowsCategoryError(
            try r.categories.reorderCategories(userId: p.user.id, orderedIds: [music.id, p.workout.id, p.study.id]), .reorderMismatch
        )
    }

    func testCannotReorderAnotherProfilesCategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        XCTAssertThrowsCategoryError(
            try r.categories.reorderCategories(userId: p.user.id, orderedIds: [other.workout.id, other.study.id]), .reorderMismatch
        )
    }

    // MARK: Delete

    func testDeleteAnUnusedCategoryRemovesItAndItsSubcategories() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        r.clock.set(30)
        try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertEqual(try r.categories.categories(for: p.user.id, includeArchived: true).map(\.name), ["Study"])
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id, includeArchived: true), [])
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM subcategories WHERE deleted_at = 30 AND updated_at = 30"), 3)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories WHERE deleted_at = 30 AND updated_at = 30"), 1)
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM categories"), 2, "soft delete: the row is still there")
    }

    func testDeletingACategoryWithHistoryIsRefused() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        try insertSession(r, user: p.user, category: p.workout)
        XCTAssertThrowsCategoryError(try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id), .hasHistory)
        XCTAssertEqual(try r.categories.categories(for: p.user.id).map(\.name), ["Study", "Workout"])
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).count, 3)
    }

    func testDeletingACategoryWithARunningTimerIsRefused() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        try insertSession(r, user: p.user, category: p.workout, end: nil)
        XCTAssertThrowsCategoryError(try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id), .hasHistory)
    }

    func testACategoryWhoseSessionsWereAllDeletedCanBeDeleted() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        var session = try insertSession(r, user: p.user, category: p.workout)
        try r.db.writer.write { try session.softDelete($0, at: 5) }
        XCTAssertNoThrow(try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id))
    }

    func testDeletingLeavesOtherCategoriesAlone() throws {
        let r = try makeRepos(now: 10)
        let p = try seedProfile(r)
        r.clock.set(30)
        try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertEqual(try r.categories.categories(for: p.user.id), [p.study])
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.study.id).count, 3)
    }

    // MARK: Isolation

    func testEveryCategoryWriteIgnoresAnotherProfilesIds() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        let theirs = other.workout.id
        let me = p.user.id
        XCTAssertThrowsCategoryError(try r.categories.renameCategory(userId: me, id: theirs, to: "Mine"), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.updateCategoryAppearance(userId: me, id: theirs, color: "#000000", icon: nil), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.archiveCategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.restoreCategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.deleteCategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.addSubcategory(userId: me, categoryId: theirs, kind: .activity, name: "Swim"), .notFound)
        XCTAssertEqual(try r.categories.categories(for: other.user.id), [other.study, other.workout], "their data is untouched")
    }

    func testUnknownAndDeletedCategoryIdsAreNotFound() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(try r.categories.renameCategory(userId: p.user.id, id: UUID(), to: "X"), .notFound)
        try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertThrowsCategoryError(try r.categories.renameCategory(userId: p.user.id, id: p.workout.id, to: "X"), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.deleteCategory(userId: p.user.id, id: p.workout.id), .notFound)
    }

    // MARK: Errors

    func testEveryErrorHasAMessage() {
        let all: [CategoryError] = [
            .emptyName, .nameTooLong(max: 40), .duplicateName("A"), .duplicateArchivedName("A"),
            .invalidColor("x"), .notFound, .hasHistory, .timerRunning, .reorderMismatch,
        ]
        for error in all {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty, "\(error)")
        }
        XCTAssertTrue(CategoryError.duplicateArchivedName("Run").errorDescription!.contains("Run"))
        XCTAssertTrue(CategoryError.nameTooLong(max: 40).errorDescription!.contains("40"))
    }
}
