import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 3: subjects and activities (sub categories), plus the first-subject prompt and history lookups.
final class SubcategoryManagementTests: XCTestCase {

    private func subjects(_ r: Repos, _ p: SeededProfile, archived: Bool = false) throws -> [String] {
        try r.categories.subcategories(for: p.user.id, categoryId: p.study.id, kind: .subject, includeArchived: archived).map(\.name)
    }

    // MARK: Add

    func testAddSubjectsInOrder() throws {
        let r = try makeRepos(now: 7)
        let p = try seedProfile(r)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: " Calculus ")
        let phys = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Physics")
        XCTAssertEqual(calc.name, "Calculus")
        XCTAssertEqual(calc.kind, .subject)
        XCTAssertEqual(calc.userId, p.user.id)
        XCTAssertEqual(calc.categoryId, p.study.id)
        XCTAssertEqual(calc.createdAt, 7)
        XCTAssertEqual([calc.sortOrder, phys.sortOrder], [0, 1])
        XCTAssertEqual(try subjects(r, p), ["Calculus", "Physics"])
    }

    func testAddActivityGoesAfterTheSeededOnes() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let swim = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.workout.id, kind: .activity, name: "Swim")
        XCTAssertEqual(swim.sortOrder, 3)
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.name),
                       ["Walk", "Run", "Strength training", "Swim"])
    }

    func testSubjectsCanBeAddedToWorkoutAndActivitiesToNewCategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let music = try r.categories.addCategory(userId: p.user.id, name: "Music", color: "#000000")
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: p.user.id, categoryId: music.id, kind: .activity, name: "Practice"))
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: p.user.id, categoryId: music.id, kind: .subject, name: "Piano"))
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: p.user.id, categoryId: p.workout.id, kind: .subject, name: "Legs"))
    }

    func testAddSubcategoryValidatesTheName() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "\n "), .emptyName
        )
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: String(repeating: "a", count: 41)),
            .nameTooLong(max: 40)
        )
    }

    func testSubcategoryNamesAreUniqueIgnoringCaseWithinCategoryAndKind() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let id = p.user.id
        _ = try r.categories.addSubcategory(userId: id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: id, categoryId: p.study.id, kind: .subject, name: "CALCULUS"), .duplicateName("CALCULUS")
        )
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: id, categoryId: p.workout.id, kind: .activity, name: "run"), .duplicateName("run")
        )
        // Same name is fine as the other kind, in another category, or for another profile.
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: id, categoryId: p.study.id, kind: .activity, name: "Calculus"))
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: id, categoryId: p.study.id, kind: .subject, name: "Run"))
        let other = try seedProfile(r, name: "Anu")
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: other.user.id, categoryId: other.study.id, kind: .subject, name: "Calculus"))
    }

    func testDatabaseItselfRejectsCaseInsensitiveDuplicateSubcategories() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertConstraintViolation(try r.db.writer.write { db in
            try Subcategory(userId: p.user.id, categoryId: p.workout.id, kind: .activity, name: "WALK", createdAt: 1).insert(db)
        })
    }

    func testAddingTheNameOfAnArchivedSubcategorySaysToRestoreIt() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: run.id)
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: p.user.id, categoryId: p.workout.id, kind: .activity, name: "RUN"),
            .duplicateArchivedName("Run")
        )
    }

    func testAddToAnArchivedCategoryIsAllowedButToADeletedOneIsNot() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.workout.id)
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: p.user.id, categoryId: p.workout.id, kind: .activity, name: "Swim"))
        try r.categories.deleteCategory(userId: p.user.id, id: p.study.id)
        XCTAssertThrowsCategoryError(
            try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus"), .notFound
        )
    }

    // MARK: Rename

    func testRenameSubcategory() throws {
        let r = try makeRepos(now: 1)
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        r.clock.set(5)
        let renamed = try r.categories.renameSubcategory(userId: p.user.id, id: run.id, to: "Jog")
        XCTAssertEqual(renamed.name, "Jog")
        XCTAssertEqual(renamed.updatedAt, 5)
        XCTAssertEqual(renamed.sortOrder, run.sortOrder)
        XCTAssertThrowsCategoryError(try r.categories.renameSubcategory(userId: p.user.id, id: run.id, to: "walk"), .duplicateName("walk"))
        XCTAssertEqual(try r.categories.renameSubcategory(userId: p.user.id, id: run.id, to: "JOG").name, "JOG", "own name, new case")
    }

    func testRenameToAnArchivedSiblingsNameSaysToRestoreIt() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: try p.activity("Walk", in: r).id)
        XCTAssertThrowsCategoryError(
            try r.categories.renameSubcategory(userId: p.user.id, id: try p.activity("Run", in: r).id, to: "walk"),
            .duplicateArchivedName("Walk")
        )
    }

    // MARK: Archive and restore

    func testArchivedSubcategoryIsHiddenFromPickersButKeptInHistory() throws {
        let r = try makeRepos(now: 3)
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        let session = try insertSession(r, user: p.user, category: p.workout, activity: run)
        r.clock.set(8)
        let archived = try r.categories.archiveSubcategory(userId: p.user.id, id: run.id)
        XCTAssertEqual(archived.archivedAt, 8)
        XCTAssertEqual(archived.updatedAt, 8)
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.name), ["Walk", "Strength training"])
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id, includeArchived: true).map(\.name),
                       ["Walk", "Run", "Strength training"])
        let stored = try r.db.writer.read { try Session.fetchOne($0, key: ["id": session.id.uuidString]) }
        XCTAssertEqual(stored?.activityId, run.id, "the session still points at Run")
    }

    func testArchivingASubcategoryUsedByTheRunningTimerIsAllowed() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        try insertSession(r, user: p.user, category: p.workout, activity: run, end: nil)
        XCTAssertNoThrow(try r.categories.archiveSubcategory(userId: p.user.id, id: run.id))
    }

    func testArchiveTwiceAndRestoreActiveAreNoOps() throws {
        let r = try makeRepos(now: 3)
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        XCTAssertEqual(try r.categories.restoreSubcategory(userId: p.user.id, id: run.id), run)
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: run.id)
        r.clock.set(9)
        let again = try r.categories.archiveSubcategory(userId: p.user.id, id: run.id)
        XCTAssertEqual(again.archivedAt, 3)
        XCTAssertEqual(again.updatedAt, 3)
    }

    func testRestoreGoesToTheEndOfItsList() throws {
        let r = try makeRepos(now: 1)
        let p = try seedProfile(r)
        let walk = try p.activity("Walk", in: r)
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: walk.id)
        r.clock.set(4)
        let restored = try r.categories.restoreSubcategory(userId: p.user.id, id: walk.id)
        XCTAssertNil(restored.archivedAt)
        XCTAssertEqual(restored.updatedAt, 4)
        XCTAssertEqual(restored.sortOrder, 3)
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.name),
                       ["Run", "Strength training", "Walk"])
    }

    func testRestoreTheOnlyItemOfItsKindStartsAtZero() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: calc.id)
        XCTAssertEqual(try r.categories.restoreSubcategory(userId: p.user.id, id: calc.id).sortOrder, 0)
    }

    // MARK: Reorder

    func testReorderActivities() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let all = try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id)
        try r.categories.reorderSubcategories(
            userId: p.user.id, categoryId: p.workout.id, kind: .activity, orderedIds: all.reversed().map(\.id)
        )
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.name),
                       ["Strength training", "Run", "Walk"])
    }

    func testReorderSubcategoriesMustMatchTheActiveListOfThatKind() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        let activities = try r.categories.subcategories(for: p.user.id, categoryId: p.study.id, kind: .activity).map(\.id)
        // Mixing kinds is rejected.
        XCTAssertThrowsCategoryError(
            try r.categories.reorderSubcategories(userId: p.user.id, categoryId: p.study.id, kind: .activity, orderedIds: activities + [calc.id]),
            .reorderMismatch
        )
        // Another category's items are rejected.
        let workoutIds = try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id).map(\.id)
        XCTAssertThrowsCategoryError(
            try r.categories.reorderSubcategories(userId: p.user.id, categoryId: p.study.id, kind: .activity, orderedIds: workoutIds),
            .reorderMismatch
        )
        // Archived ones are not part of the list.
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: activities[0])
        XCTAssertThrowsCategoryError(
            try r.categories.reorderSubcategories(userId: p.user.id, categoryId: p.study.id, kind: .activity, orderedIds: activities),
            .reorderMismatch
        )
        XCTAssertNoThrow(try r.categories.reorderSubcategories(
            userId: p.user.id, categoryId: p.study.id, kind: .activity, orderedIds: Array(activities.dropFirst().reversed())
        ))
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.study.id, kind: .activity).map(\.name), ["Test", "Self-study"])
    }

    // MARK: Delete

    func testDeleteAnUnusedSubcategory() throws {
        let r = try makeRepos(now: 1)
        let p = try seedProfile(r)
        let walk = try p.activity("Walk", in: r)
        r.clock.set(6)
        try r.categories.deleteSubcategory(userId: p.user.id, id: walk.id)
        XCTAssertEqual(try r.categories.subcategories(for: p.user.id, categoryId: p.workout.id, includeArchived: true).map(\.name),
                       ["Run", "Strength training"])
        XCTAssertEqual(try rawCount(r.db, "SELECT COUNT(*) FROM subcategories WHERE name = 'Walk' AND deleted_at = 6 AND updated_at = 6"), 1)
        XCTAssertNoThrow(try r.categories.addSubcategory(userId: p.user.id, categoryId: p.workout.id, kind: .activity, name: "Walk"),
                         "a deleted name can be reused")
    }

    func testDeletingASubcategoryUsedAsSubjectOrActivityIsRefused() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        let lecture = try p.activity("Lecture", in: r)
        try insertSession(r, user: p.user, category: p.study, subject: calc, activity: lecture)
        XCTAssertThrowsCategoryError(try r.categories.deleteSubcategory(userId: p.user.id, id: calc.id), .hasHistory)
        XCTAssertThrowsCategoryError(try r.categories.deleteSubcategory(userId: p.user.id, id: lecture.id), .hasHistory)
        XCTAssertNoThrow(try r.categories.deleteSubcategory(userId: p.user.id, id: try p.activity("Test", in: r).id))
    }

    func testSubcategoryOnlyUsedByDeletedSessionsCanBeDeleted() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let run = try p.activity("Run", in: r)
        var session = try insertSession(r, user: p.user, category: p.workout, activity: run)
        try r.db.writer.write { try session.softDelete($0, at: 9) }
        XCTAssertNoThrow(try r.categories.deleteSubcategory(userId: p.user.id, id: run.id))
    }

    // MARK: Isolation

    func testEverySubcategoryWriteIgnoresAnotherProfilesIds() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        let theirs = try other.activity("Run", in: r).id
        let me = p.user.id
        XCTAssertThrowsCategoryError(try r.categories.renameSubcategory(userId: me, id: theirs, to: "Mine"), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.archiveSubcategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.restoreSubcategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(try r.categories.deleteSubcategory(userId: me, id: theirs), .notFound)
        XCTAssertThrowsCategoryError(
            try r.categories.reorderSubcategories(userId: me, categoryId: other.workout.id, kind: .activity,
                                                  orderedIds: try r.categories.subcategories(for: other.user.id, categoryId: other.workout.id).map(\.id)),
            .reorderMismatch
        )
        XCTAssertEqual(try r.categories.subcategories(for: other.user.id, categoryId: other.workout.id).map(\.name),
                       ["Walk", "Run", "Strength training"])
    }

    // MARK: History lookup

    func testIdsWithHistoryListsUsedCategoriesSubjectsAndActivities() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        let lecture = try p.activity("Lecture", in: r)
        try insertSession(r, user: p.user, category: p.study, subject: calc, activity: lecture)
        var deleted = try insertSession(r, user: p.user, category: p.workout, activity: try p.activity("Run", in: r))
        try r.db.writer.write { try deleted.softDelete($0, at: 9) }
        try insertSession(r, user: other.user, category: other.workout)
        XCTAssertEqual(try r.categories.idsWithHistory(for: p.user.id), [p.study.id, calc.id, lecture.id])
        XCTAssertEqual(try r.categories.idsWithHistory(for: other.user.id), [other.workout.id])
    }

    // MARK: First-subject prompt

    func testFirstSubjectPromptTargetsStudyUntilASubjectExists() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        XCTAssertEqual(try r.categories.firstSubjectPromptCategory(for: p.user.id), p.study)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        XCTAssertNil(try r.categories.firstSubjectPromptCategory(for: p.user.id))
        _ = try r.categories.archiveSubcategory(userId: p.user.id, id: calc.id)
        XCTAssertNil(try r.categories.firstSubjectPromptCategory(for: p.user.id), "an archived subject still counts")
        try r.categories.deleteSubcategory(userId: p.user.id, id: calc.id)
        XCTAssertEqual(try r.categories.firstSubjectPromptCategory(for: p.user.id), p.study, "a deleted one does not")
    }

    func testFirstSubjectPromptFollowsTheStudyName() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        _ = try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "STUDY")
        XCTAssertEqual(try r.categories.firstSubjectPromptCategory(for: p.user.id)?.id, p.study.id, "case is ignored")
        _ = try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "Learning")
        XCTAssertNil(try r.categories.firstSubjectPromptCategory(for: p.user.id), "no Study category, no prompt")
        _ = try r.categories.renameCategory(userId: p.user.id, id: p.study.id, to: "Study")
        _ = try r.categories.archiveCategory(userId: p.user.id, id: p.study.id)
        XCTAssertNil(try r.categories.firstSubjectPromptCategory(for: p.user.id), "archived Study, no prompt")
    }

    func testFirstSubjectPromptIsPerProfile() throws {
        let r = try makeRepos()
        let p = try seedProfile(r)
        let other = try seedProfile(r, name: "Anu")
        _ = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        XCTAssertNil(try r.categories.firstSubjectPromptCategory(for: p.user.id))
        XCTAssertEqual(try r.categories.firstSubjectPromptCategory(for: other.user.id), other.study)
    }

    // MARK: Kind labels

    func testKindLabels() {
        XCTAssertEqual(SubcategoryKind.allCases, [.subject, .activity])
        XCTAssertEqual(SubcategoryKind.subject.pluralTitle, "Subjects")
        XCTAssertEqual(SubcategoryKind.activity.pluralTitle, "Activities")
        XCTAssertEqual(SubcategoryKind.subject.singularName, "subject")
        XCTAssertEqual(SubcategoryKind.activity.singularName, "activity")
    }
}
