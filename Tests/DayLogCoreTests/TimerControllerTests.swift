import XCTest
import GRDB
@testable import DayLogCore

/// The timer screens' logic: start sheet, switch confirmation, stop + note sheet, recovery.
@MainActor
final class TimerControllerTests: XCTestCase {

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let p: SeededProfile
        let calculus: Subcategory
        let lecture: Subcategory
        let run: Subcategory

        /// A fresh controller over the same database: like the app launching again.
        @MainActor func controller(for user: User? = nil) -> TimerController {
            let c = TimerController(userId: (user ?? p.user).id, timer: timer, categories: r.categories, clock: r.clock)
            c.load()
            return c
        }

        func sessions() throws -> [Session] {
            try r.db.writer.read { try Session.live.order(Column("start_at"), Column("created_at")).fetchAll($0) }
        }
    }

    private func makeKit(now: Int64 = 1_000) throws -> Kit {
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let calculus = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        return Kit(
            r: r, timer: TimerService(database: r.db, clock: r.clock), p: p, calculus: calculus,
            lecture: try p.activity("Lecture", in: r), run: try p.activity("Run", in: r)
        )
    }

    // MARK: Start sheet

    func testBeginStartListsActiveChoicesWithNothingPreselectedTheFirstTime() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertTrue(c.beginStart(categoryId: k.p.study.id))
        let draft = try XCTUnwrap(c.draft)
        XCTAssertEqual(draft.category.id, k.p.study.id)
        XCTAssertEqual(draft.id, k.p.study.id)
        XCTAssertEqual(draft.subjects.map(\.name), ["Calculus"])
        XCTAssertEqual(draft.activities.map(\.name), ["Lecture", "Self-study", "Test"])
        XCTAssertNil(draft.subjectId)
        XCTAssertNil(draft.activityId)
    }

    func testBeginStartPreselectsTheLastChoices() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.beginStart(categoryId: k.p.study.id)
        c.draft?.subjectId = k.calculus.id
        c.draft?.activityId = k.lecture.id
        XCTAssertTrue(c.startDraft())
        c.stop()
        c.skipNote()
        c.beginStart(categoryId: k.p.study.id)
        XCTAssertEqual(c.draft?.subjectId, k.calculus.id)
        XCTAssertEqual(c.draft?.activityId, k.lecture.id)
    }

    func testBeginStartHidesArchivedChoicesAndRejectsArchivedCategory() async throws {
        let k = try makeKit()
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.lecture.id)
        let c = k.controller()
        c.beginStart(categoryId: k.p.study.id)
        XCTAssertEqual(c.draft?.activities.map(\.name), ["Self-study", "Test"])
        c.draft = nil
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: k.p.workout.id)
        XCTAssertFalse(c.beginStart(categoryId: k.p.workout.id))
        XCTAssertNil(c.draft)
        XCTAssertEqual(c.errorMessage, TimerError.categoryUnavailable.errorDescription)
    }

    func testStartFromTheSheet() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.beginStart(categoryId: k.p.study.id)
        c.draft?.subjectId = k.calculus.id
        XCTAssertTrue(c.startDraft())
        XCTAssertNil(c.draft, "the sheet closes")
        XCTAssertEqual(c.running?.title, "Study \u{00B7} Calculus")
        XCTAssertEqual(c.running?.session.startAt, 1_000)
        XCTAssertEqual(c.recent.first?.session.id, c.running?.session.id)
    }

    func testStartWithoutDetailsIgnoresThePicks() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.beginStart(categoryId: k.p.study.id)
        c.draft?.subjectId = k.calculus.id
        XCTAssertTrue(c.startWithoutDetails())
        XCTAssertEqual(c.running?.title, "Study")
        XCTAssertNil(c.running?.session.subjectId)
    }

    func testStartActionsWithoutASheetDoNothing() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertFalse(c.startDraft())
        XCTAssertFalse(c.startWithoutDetails())
        XCTAssertEqual(try k.sessions(), [])
    }

    func testElapsedIsDerivedFromTheStoredStart() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        XCTAssertNil(c.elapsed)
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(1_000 + 125)
        XCTAssertEqual(c.elapsed, 125)
    }

    func testDoubleTapOnStartCreatesOneSessionAndNoDialog() async throws {
        let k = try makeKit()
        let c = k.controller()
        let request = StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id)
        XCTAssertTrue(c.start(request))
        XCTAssertTrue(c.start(request))
        XCTAssertNil(c.pendingSwitch, "starting what is already running is not a switch")
        XCTAssertEqual(try k.sessions().count, 1)
    }

    func testInvalidStartShowsAMessage() async throws {
        let k = try makeKit()
        let c = k.controller()
        XCTAssertFalse(c.start(StartRequest(categoryId: k.p.workout.id, activityId: k.lecture.id)))
        XCTAssertEqual(c.errorMessage, TimerError.invalidActivity.errorDescription)
        XCTAssertNil(c.running)
    }

    // MARK: Switch confirmation

    func testStartingWhileRunningAsksFirst() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id))
        k.r.clock.set(1_000 + 45 * 60)
        c.beginStart(categoryId: k.p.workout.id)
        c.draft?.activityId = k.run.id
        XCTAssertTrue(c.startDraft())
        XCTAssertNil(c.draft)
        let pending = try XCTUnwrap(c.pendingSwitch)
        XCTAssertEqual(pending.message, "Stop Study \u{00B7} Calculus (running 45m) and start Workout \u{00B7} Run?")
        XCTAssertEqual(try k.sessions().count, 1, "nothing changes until the user answers")
        XCTAssertEqual(c.running?.title, "Study \u{00B7} Calculus")
    }

    func testCancelLeavesTheRunningSessionUntouched() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        let before = try k.sessions()
        c.start(StartRequest(categoryId: k.p.workout.id))
        c.cancelSwitch()
        XCTAssertNil(c.pendingSwitch)
        XCTAssertEqual(try k.sessions(), before)
        XCTAssertFalse(c.confirmSwitch(), "nothing left to confirm")
    }

    func testConfirmEndsTheOldAtTheTapStartsTheNewAndOffersANoteForTheOld() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        let old = try XCTUnwrap(c.running?.session)
        k.r.clock.set(2_000)
        c.start(StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))
        k.r.clock.set(2_010)  // the user reads the dialog for 10 seconds
        XCTAssertTrue(c.confirmSwitch())
        XCTAssertNil(c.pendingSwitch)
        let all = try k.sessions()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].id, old.id)
        XCTAssertEqual(all[0].endAt, 2_010, "ends when Stop and start is tapped")
        XCTAssertEqual(all[1].startAt, 2_010)
        XCTAssertEqual(c.running?.title, "Workout \u{00B7} Run")
        XCTAssertEqual(c.justStopped?.session.id, old.id)
    }

    func testConfirmAfterTheOldTimerWasStoppedElsewhereJustStarts() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        c.start(StartRequest(categoryId: k.p.workout.id))
        try k.timer.stop(userId: k.p.user.id)  // e.g. stopped from a notification (M5)
        XCTAssertTrue(c.confirmSwitch())
        XCTAssertEqual(c.running?.title, "Workout")
        XCTAssertNil(c.justStopped)
    }

    func testFailedSwitchKeepsTheOldTimerRunningAndSaysSo() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        let old = try XCTUnwrap(c.running)
        c.start(StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.run.id)  // archived while the dialog was open
        XCTAssertFalse(c.confirmSwitch())
        XCTAssertEqual(c.errorMessage, TimerError.invalidActivity.errorDescription)
        XCTAssertEqual(c.running, old)
    }

    // MARK: Stop and note

    func testStopThenAddANote() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(2_500)
        XCTAssertTrue(c.stop())
        XCTAssertNil(c.running)
        let stopped = try XCTUnwrap(c.justStopped)
        XCTAssertEqual(stopped.session.endAt, 2_500, "end time recorded at the tap, before the note")
        k.r.clock.set(2_600)
        XCTAssertTrue(c.saveNote("Finished set 4"))
        XCTAssertNil(c.justStopped)
        let saved = try XCTUnwrap(try k.sessions().first)
        XCTAssertEqual(saved.note, "Finished set 4")
        XCTAssertEqual(saved.endAt, 2_500, "writing the note took 100 s but the end time did not move")
        XCTAssertEqual(c.recent.first?.session.note, "Finished set 4")
    }

    func testSkipOrDismissKeepsTheSessionWithoutANote() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(1_600)
        c.stop()
        c.skipNote()
        XCTAssertNil(c.justStopped)
        let saved = try XCTUnwrap(try k.sessions().first)
        XCTAssertNil(saved.note)
        XCTAssertEqual(saved.endAt, 1_600)
        XCTAssertFalse(c.saveNote("late"), "no sheet open")
    }

    func testBadNoteKeepsTheSheetOpen() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        c.stop()
        XCTAssertFalse(c.saveNote(String(repeating: "a", count: 2_001)))
        XCTAssertNotNil(c.justStopped)
        XCTAssertEqual(c.errorMessage, TimerError.noteTooLong(max: 2_000).errorDescription)
    }

    func testDoubleTapOnStopIsHarmless() async throws {
        let k = try makeKit(now: 1_000)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(1_100)
        c.stop()
        let first = c.justStopped
        k.r.clock.set(1_101)
        XCTAssertTrue(c.stop())
        XCTAssertNil(c.errorMessage)
        XCTAssertEqual(c.justStopped, first)
        XCTAssertEqual(try k.sessions().first?.endAt, 1_100)
    }

    func testEditNoteLater() async throws {
        let k = try makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        c.stop()
        c.skipNote()
        let id = try XCTUnwrap(c.recent.first?.session.id)
        XCTAssertTrue(c.editNote(sessionId: id, text: "Added later"))
        XCTAssertEqual(c.recent.first?.session.note, "Added later")
        XCTAssertTrue(c.editNote(sessionId: id, text: ""))
        XCTAssertNil(c.recent.first?.session.note)
        XCTAssertFalse(c.editNote(sessionId: UUID(), text: "x"))
        XCTAssertEqual(c.errorMessage, TimerError.sessionNotFound.errorDescription)
    }

    // MARK: Recovery and isolation

    func testARelaunchedControllerRecoversTheRunningTimer() async throws {
        let k = try makeKit(now: 1_000)
        k.controller().start(StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id))
        k.r.clock.set(1_000 + 3_600)
        let relaunched = k.controller()
        XCTAssertEqual(relaunched.running?.title, "Study \u{00B7} Calculus")
        XCTAssertEqual(relaunched.elapsed, 3_600)
    }

    func testEachProfileSeesOnlyItsOwnTimer() async throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        let theirs = k.controller(for: other.user)
        XCTAssertNil(theirs.running)
        XCTAssertEqual(theirs.recent, [])
        XCTAssertFalse(theirs.start(StartRequest(categoryId: k.p.workout.id)), "can't start in someone else's category")
        XCTAssertTrue(theirs.stop(), "nothing of theirs is running; my timer is untouched")
        XCTAssertNotNil(k.controller().running)
    }

    func testRecentListIsLimited() async throws {
        let k = try makeKit()
        for i in 0..<5 { try insertSession(k.r, user: k.p.user, category: k.p.study, start: Int64(i * 100), end: Int64(i * 100 + 50)) }
        let c = TimerController(userId: k.p.user.id, timer: k.timer, categories: k.r.categories, clock: k.r.clock, recentLimit: 3)
        c.load()
        XCTAssertEqual(c.recent.map(\.session.startAt), [400, 300, 200])
    }

    func testEnvironmentBuildsALoadedTimerController() async throws {
        let env = try AppEnvironment.inMemory(clock: FixedClock(5))
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        let study = try XCTUnwrap(try env.categories.categories(for: user.id).first)
        try env.timer.start(userId: user.id, StartRequest(categoryId: study.id))
        XCTAssertEqual(env.timerController(for: user).running?.title, "Study")
    }
}
