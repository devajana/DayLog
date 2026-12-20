import XCTest
import GRDB
@testable import DayLogCore

@MainActor
final class CategoriesControllerTests: XCTestCase {

    private struct Kit {
        let r: Repos
        let kv: InMemoryKeyValueStore
        let p: SeededProfile

        @MainActor func controller(for user: User? = nil) -> CategoriesController {
            let c = CategoriesController(userId: (user ?? p.user).id, repository: r.categories, store: kv)
            c.load()
            return c
        }
    }

    private func makeKit() throws -> Kit {
        let r = try makeRepos()
        return Kit(r: r, kv: InMemoryKeyValueStore(), p: try seedProfile(r))
    }

    // MARK: Loading

    func testLoadShowsTheSeededDefaults() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertNil(c.errorMessage)
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout"])
        XCTAssertEqual(c.active[0].activities.map(\.name), ["Lecture", "Self-study", "Test"])
        XCTAssertEqual(c.active[0].subjects, [])
        XCTAssertEqual(c.active[1].items(.activity).map(\.name), ["Walk", "Run", "Strength training"])
        XCTAssertEqual(c.archived, [])
        XCTAssertEqual(c.idsWithHistory, [])
    }

    func testAControllerOnlySeesItsOwnProfile() async throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let mine = k.controller()
        XCTAssertTrue(mine.addCategory(name: "Music", color: "#000000", icon: nil))
        let theirs = k.controller(for: other.user)
        XCTAssertEqual(theirs.active.map(\.category.name), ["Study", "Workout"])
        XCTAssertFalse(theirs.renameCategory(k.p.study.id, to: "Hijack"))
        XCTAssertEqual(theirs.errorMessage, CategoryError.notFound.errorDescription)
        XCTAssertEqual(try k.r.categories.categories(for: k.p.user.id).map(\.name), ["Study", "Workout", "Music"])
    }

    func testGroupLookupFindsActiveAndArchived() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.archiveCategory(k.p.workout.id))
        XCTAssertEqual(c.group(for: k.p.study.id)?.category.name, "Study")
        XCTAssertEqual(c.group(for: k.p.workout.id)?.category.name, "Workout")
        XCTAssertNil(c.group(for: UUID()))
    }

    // MARK: Categories

    func testAddRenameRecolorArchiveRestoreDelete() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.addCategory(name: "Music", color: "#9333EA", icon: "music.note"))
        let music = try XCTUnwrap(c.active.last?.category)
        XCTAssertEqual(music.name, "Music")

        XCTAssertTrue(c.renameCategory(music.id, to: "Piano"))
        XCTAssertEqual(c.active.last?.category.name, "Piano")

        XCTAssertTrue(c.updateAppearance(music.id, color: "#DC2626", icon: "pencil"))
        XCTAssertEqual(c.active.last?.category.color, "#DC2626")
        XCTAssertEqual(c.active.last?.category.icon, "pencil")

        XCTAssertTrue(c.archiveCategory(music.id))
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout"])
        XCTAssertEqual(c.archived.map(\.category.name), ["Piano"])

        XCTAssertTrue(c.restoreCategory(music.id))
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout", "Piano"])
        XCTAssertEqual(c.archived, [])

        XCTAssertTrue(c.canDelete(music.id))
        XCTAssertTrue(c.deleteCategory(music.id))
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout"])
    }

    func testErrorsBecomeMessagesAndClearOnSuccess() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertFalse(c.addCategory(name: "study", color: "#000000", icon: nil))
        XCTAssertEqual(c.errorMessage, CategoryError.duplicateName("study").errorDescription)
        XCTAssertFalse(c.addCategory(name: "Music", color: "purple", icon: nil))
        XCTAssertEqual(c.errorMessage, CategoryError.invalidColor("purple").errorDescription)
        XCTAssertTrue(c.addCategory(name: "Music", color: "#000000", icon: nil))
        XCTAssertNil(c.errorMessage)
    }

    func testCategoryWithHistoryCannotBeDeletedButCanBeArchived() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.workout)
        let c = k.controller()
        XCTAssertFalse(c.canDelete(k.p.workout.id))
        XCTAssertTrue(c.canDelete(k.p.study.id))
        XCTAssertFalse(c.deleteCategory(k.p.workout.id))
        XCTAssertEqual(c.errorMessage, CategoryError.hasHistory.errorDescription)
        XCTAssertEqual(c.active.count, 2)
        XCTAssertTrue(c.archiveCategory(k.p.workout.id))
        XCTAssertEqual(c.archived.map(\.category.name), ["Workout"])
    }

    func testRunningTimerBlocksArchivingWithAMessage() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, end: nil)
        let c = k.controller()
        XCTAssertFalse(c.archiveCategory(k.p.study.id))
        XCTAssertEqual(c.errorMessage, CategoryError.timerRunning.errorDescription)
    }

    func testMoveCategoriesLikeSwiftUIOnMove() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.addCategory(name: "Music", color: "#000000", icon: nil))
        // Drag "Music" (row 2) to the top.
        XCTAssertTrue(c.moveCategories(from: IndexSet(integer: 2), to: 0))
        XCTAssertEqual(c.active.map(\.category.name), ["Music", "Study", "Workout"])
        // Drag "Music" (row 0) to the bottom: SwiftUI passes destination = count.
        XCTAssertTrue(c.moveCategories(from: IndexSet(integer: 0), to: 3))
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout", "Music"])
        XCTAssertEqual(try k.r.categories.categories(for: k.p.user.id).map(\.name), ["Study", "Workout", "Music"], "saved")
    }

    func testStaleMoveReloadsInsteadOfCorruptingTheOrder() async throws {
        let k = try makeKit()
        let c = k.controller()
        // Another screen adds a category behind this controller's back.
        _ = try k.r.categories.addCategory(userId: k.p.user.id, name: "Music", color: "#000000")
        XCTAssertFalse(c.moveCategories(from: IndexSet(integer: 1), to: 0))
        XCTAssertEqual(c.errorMessage, CategoryError.reorderMismatch.errorDescription)
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout", "Music"], "reloaded after the failure")
    }

    // MARK: Subjects and activities

    func testSubcategoryLifecycle() async throws {
        let k = try makeKit()
        let c = k.controller()
        let study = k.p.study.id
        XCTAssertTrue(c.addSubcategory(categoryId: study, kind: .subject, name: "Calculus"))
        XCTAssertTrue(c.addSubcategory(categoryId: study, kind: .subject, name: "Physics"))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Calculus", "Physics"])

        let calc = try XCTUnwrap(c.group(for: study)?.subjects.first)
        XCTAssertTrue(c.renameSubcategory(calc.id, to: "Maths"))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Maths", "Physics"])

        XCTAssertTrue(c.moveSubcategories(categoryId: study, kind: .subject, from: IndexSet(integer: 1), to: 0))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Physics", "Maths"])

        XCTAssertTrue(c.archiveSubcategory(calc.id))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Physics"])
        XCTAssertEqual(c.group(for: study)?.archivedSubcategories.map(\.name), ["Maths"])

        XCTAssertTrue(c.restoreSubcategory(calc.id))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Physics", "Maths"])
        XCTAssertEqual(c.group(for: study)?.archivedSubcategories, [])

        XCTAssertTrue(c.deleteSubcategory(calc.id))
        XCTAssertEqual(c.group(for: study)?.subjects.map(\.name), ["Physics"])
    }

    func testMoveActivities() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.moveSubcategories(categoryId: k.p.workout.id, kind: .activity, from: IndexSet(integer: 2), to: 0))
        XCTAssertEqual(c.group(for: k.p.workout.id)?.activities.map(\.name), ["Strength training", "Walk", "Run"])
    }

    func testMovingInAnUnknownCategoryChangesNothing() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.moveSubcategories(categoryId: UUID(), kind: .activity, from: IndexSet(integer: 0), to: 0),
                      "an empty reorder of an empty list is harmless")
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout"])
    }

    func testUsedSubcategoryCannotBeDeleted() async throws {
        let k = try makeKit()
        let run = try k.p.activity("Run", in: k.r)
        try insertSession(k.r, user: k.p.user, category: k.p.workout, activity: run)
        let c = k.controller()
        XCTAssertFalse(c.canDelete(run.id))
        XCTAssertFalse(c.deleteSubcategory(run.id))
        XCTAssertEqual(c.errorMessage, CategoryError.hasHistory.errorDescription)
        XCTAssertTrue(c.archiveSubcategory(run.id))
    }

    // MARK: First-run prompt

    func testFirstSubjectPromptShowsForANewProfile() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.showsFirstSubjectPrompt)
        XCTAssertEqual(c.firstSubjectCategory?.id, k.p.study.id)
    }

    func testAddingTheFirstSubjectHidesThePrompt() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertFalse(c.addFirstSubject(name: "  "))
        XCTAssertEqual(c.errorMessage, CategoryError.emptyName.errorDescription)
        XCTAssertTrue(c.showsFirstSubjectPrompt, "still showing after a bad name")
        XCTAssertTrue(c.addFirstSubject(name: "Calculus"))
        XCTAssertFalse(c.showsFirstSubjectPrompt)
        XCTAssertEqual(c.group(for: k.p.study.id)?.subjects.map(\.name), ["Calculus"])
        XCTAssertFalse(c.addFirstSubject(name: "Physics"), "no prompt, nothing to add to")
    }

    func testNotNowIsRememberedAcrossRelaunchesPerProfile() async throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let c = k.controller()
        c.dismissFirstSubjectPrompt()
        XCTAssertFalse(c.showsFirstSubjectPrompt)
        XCTAssertNotNil(c.firstSubjectCategory, "the target still exists; only the prompt is dismissed")
        XCTAssertFalse(k.controller().showsFirstSubjectPrompt, "a new controller (relaunch) remembers")
        XCTAssertTrue(k.controller(for: other.user).showsFirstSubjectPrompt, "the other profile still gets it")
    }

    func testPromptHiddenWhenThereIsNoStudyCategory() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.renameCategory(k.p.study.id, to: "Learning"))
        XCTAssertFalse(c.showsFirstSubjectPrompt)
        XCTAssertNil(c.firstSubjectCategory)
    }

    func testPromptKeyIsPerProfile() async {
        let a = UUID(), b = UUID()
        XCTAssertNotEqual(CategoriesController.promptDismissedKey(for: a), CategoriesController.promptDismissedKey(for: b))
        XCTAssertTrue(CategoriesController.promptDismissedKey(for: a).hasSuffix(a.uuidString))
    }

    // MARK: Environment

    func testEnvironmentBuildsALoadedControllerSharingTheStore() async throws {
        let kv = InMemoryKeyValueStore()
        let env = try AppEnvironment.inMemory(clock: FixedClock(1), keyValueStore: kv)
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        let c = env.categoriesController(for: user)
        XCTAssertEqual(c.active.map(\.category.name), ["Study", "Workout"])
        c.dismissFirstSubjectPrompt()
        XCTAssertNotNil(kv.string(forKey: CategoriesController.promptDismissedKey(for: user.id)))
    }

    // MARK: Reorder helper (same semantics as SwiftUI's move(fromOffsets:toOffset:))

    func testReorderedMatchesSwiftUIMoveSemantics() async {
        let items = ["a", "b", "c", "d"]
        let move = { (from: [Int], to: Int) in CategoriesController.reordered(items, moving: IndexSet(from), to: to) }
        XCTAssertEqual(move([0], 0), ["a", "b", "c", "d"])
        XCTAssertEqual(move([0], 1), ["a", "b", "c", "d"], "dropping just below itself is a no-op")
        XCTAssertEqual(move([0], 2), ["b", "a", "c", "d"])
        XCTAssertEqual(move([0], 4), ["b", "c", "d", "a"])
        XCTAssertEqual(move([3], 0), ["d", "a", "b", "c"])
        XCTAssertEqual(move([1, 3], 0), ["b", "d", "a", "c"])
        XCTAssertEqual(move([0, 2], 4), ["b", "d", "a", "c"])
        XCTAssertEqual(move([], 2), items)
        XCTAssertEqual(move([9], 0), items, "out-of-range offsets are ignored")
        XCTAssertEqual(move([1], 99), ["a", "c", "d", "b"], "destination is clamped")
    }
}
