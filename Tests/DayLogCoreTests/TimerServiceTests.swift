import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 4: starting, stopping and switching timers, notes, recovery, and validation.
final class TimerServiceTests: XCTestCase {

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let p: SeededProfile
        let calculus: Subcategory
        let lecture: Subcategory
        let run: Subcategory
    }

    private func makeKit(now: Int64 = 10_000) throws -> Kit {
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let calculus = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        return Kit(
            r: r, timer: TimerService(database: r.db, clock: r.clock), p: p, calculus: calculus,
            lecture: try p.activity("Lecture", in: r), run: try p.activity("Run", in: r)
        )
    }

    private func studyCalculusLecture(_ k: Kit) -> StartRequest {
        StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id, activityId: k.lecture.id)
    }

    private func liveSessions(_ k: Kit) throws -> [Session] {
        try k.r.db.writer.read { try Session.live.order(Column("start_at"), Column("created_at")).fetchAll($0) }
    }

    // MARK: Start

    func testStartWithSubjectAndActivity() throws {
        let k = try makeKit(now: 10_000)
        let s = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        XCTAssertEqual(s.userId, k.p.user.id)
        XCTAssertEqual(s.categoryId, k.p.study.id)
        XCTAssertEqual(s.subjectId, k.calculus.id)
        XCTAssertEqual(s.activityId, k.lecture.id)
        XCTAssertEqual(s.startAt, 10_000, "start time is the moment Start is tapped")
        XCTAssertNil(s.endAt)
        XCTAssertNil(s.endReason)
        XCTAssertNil(s.note)
        XCTAssertEqual(s.checkInInterval, 1_800)
        XCTAssertEqual(s.checkInsAnswered, 0)
        XCTAssertEqual(try liveSessions(k), [s])
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), s)
    }

    func testStartWithoutDetails() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        XCTAssertNil(s.subjectId)
        XCTAssertNil(s.activityId)
        XCTAssertTrue(s.isRunning)
    }

    func testStartWithOnlyOneOfSubjectOrActivity() throws {
        let k = try makeKit()
        let a = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id))
        XCTAssertEqual(a.subjectId, k.calculus.id)
        XCTAssertNil(a.activityId)
        try k.timer.stop(userId: k.p.user.id)
        let b = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))
        XCTAssertNil(b.subjectId)
        XCTAssertEqual(b.activityId, k.run.id)
    }

    func testStartWhileRunningThrowsAndChangesNothing() throws {
        let k = try makeKit(now: 100)
        let first = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        k.r.clock.set(500)
        XCTAssertThrowsError(try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))) { error in
            XCTAssertEqual(error as? TimerError, .sessionAlreadyRunning(first), "the error carries the running session for the dialog")
        }
        XCTAssertEqual(try liveSessions(k), [first], "the running session is untouched")
    }

    func testRapidDoubleTapOnStartCreatesOneSession() throws {
        let k = try makeKit()
        let request = studyCalculusLecture(k)
        let first = try k.timer.start(userId: k.p.user.id, request)
        XCTAssertThrowsError(try k.timer.start(userId: k.p.user.id, request))
        XCTAssertEqual(try liveSessions(k), [first])
    }

    func testTwoProfilesCanRunTimersAtOnce() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let mine = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.workout.id))
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), mine)
        XCTAssertEqual(try k.timer.runningSession(for: other.user.id), theirs)
    }

    // MARK: Validation (closes the M2 known gap: ownership and kind are checked here)

    func testStartRejectsAnotherProfilesCategory() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        XCTAssertThrowsError(try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: other.study.id))) {
            XCTAssertEqual($0 as? TimerError, .categoryUnavailable)
        }
        XCTAssertEqual(try liveSessions(k), [])
    }

    func testStartRejectsUnknownArchivedOrDeletedCategory() throws {
        let k = try makeKit()
        let id = k.p.user.id
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: UUID())))
        _ = try k.r.categories.archiveCategory(userId: id, id: k.p.workout.id)
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.workout.id))) {
            XCTAssertEqual($0 as? TimerError, .categoryUnavailable)
        }
        let music = try k.r.categories.addCategory(userId: id, name: "Music", color: "#000000")
        try k.r.categories.deleteCategory(userId: id, id: music.id)
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: music.id))) {
            XCTAssertEqual($0 as? TimerError, .categoryUnavailable)
        }
    }

    func testStartRejectsASubjectUsedAsAnActivityAndViceVersa() throws {
        let k = try makeKit()
        let id = k.p.user.id
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.study.id, activityId: k.calculus.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidActivity)
        }
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.study.id, subjectId: k.lecture.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidSubject)
        }
    }

    func testStartRejectsSubcategoriesOfAnotherCategoryOrProfile() throws {
        let k = try makeKit()
        let id = k.p.user.id
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.workout.id, activityId: k.lecture.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidActivity, "Lecture belongs to Study, not Workout")
        }
        let other = try seedProfile(k.r, name: "Anu")
        let theirRun = try other.activity("Run", in: k.r)
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.workout.id, activityId: theirRun.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidActivity)
        }
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.study.id, subjectId: UUID()))) {
            XCTAssertEqual($0 as? TimerError, .invalidSubject)
        }
        XCTAssertEqual(try liveSessions(k), [])
    }

    func testStartRejectsArchivedOrDeletedSubcategories() throws {
        let k = try makeKit()
        let id = k.p.user.id
        _ = try k.r.categories.archiveSubcategory(userId: id, id: k.calculus.id)
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidSubject)
        }
        try k.r.categories.deleteSubcategory(userId: id, id: k.run.id)
        XCTAssertThrowsError(try k.timer.start(userId: id, StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidActivity)
        }
    }

    // MARK: Stop

    func testStopRecordsTheExactTapTime() throws {
        let k = try makeKit(now: 1_000)
        let started = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        k.r.clock.set(1_000 + 2_723)
        let stopped = try k.timer.stop(userId: k.p.user.id)
        XCTAssertEqual(stopped.id, started.id)
        XCTAssertEqual(stopped.endAt, 3_723)
        XCTAssertEqual(stopped.endReason, .manual)
        XCTAssertEqual(stopped.updatedAt, 3_723)
        XCTAssertEqual(stopped.duration(now: 99_999), 2_723)
        XCTAssertEqual(stopped.subjectId, k.calculus.id, "choices are kept")
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
        XCTAssertEqual(try liveSessions(k), [stopped])
    }

    func testStopInTheSameSecondAsStartGivesZeroDuration() throws {
        let k = try makeKit(now: 50)
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        XCTAssertEqual(try k.timer.stop(userId: k.p.user.id).duration(now: 0), 0)
    }

    func testStopNeverEndsBeforeTheStartEvenIfTheClockWentBack() throws {
        let k = try makeKit(now: 5_000)
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(4_000)  // user moved the phone's clock back
        let stopped = try k.timer.stop(userId: k.p.user.id)
        XCTAssertEqual(stopped.endAt, 5_000)
    }

    func testStopWithNothingRunningThrowsNotRunning() throws {
        let k = try makeKit()
        XCTAssertThrowsError(try k.timer.stop(userId: k.p.user.id)) { XCTAssertEqual($0 as? TimerError, .notRunning) }
    }

    func testDoubleTapOnStopEndsOnceAtTheFirstTap() throws {
        let k = try makeKit(now: 100)
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(200)
        let first = try k.timer.stop(userId: k.p.user.id)
        k.r.clock.set(201)
        XCTAssertThrowsError(try k.timer.stop(userId: k.p.user.id))
        XCTAssertEqual(try liveSessions(k), [first])
        XCTAssertEqual(first.endAt, 200)
    }

    func testStopOnlyAffectsTheProfilesOwnTimer() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.study.id))
        XCTAssertThrowsError(try k.timer.stop(userId: k.p.user.id))
        XCTAssertEqual(try k.timer.runningSession(for: other.user.id), theirs)
    }

    // MARK: Switch (stop and start)

    func testStopAndStartEndsTheOldAtTheTapAndStartsTheNewAtTheSameMoment() throws {
        let k = try makeKit(now: 1_000)
        let old = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        k.r.clock.set(3_700)
        let result = try k.timer.stopAndStart(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))
        XCTAssertEqual(result.stopped?.id, old.id)
        XCTAssertEqual(result.stopped?.endAt, 3_700)
        XCTAssertEqual(result.stopped?.endReason, .manual)
        XCTAssertEqual(result.started.startAt, 3_700)
        XCTAssertEqual(result.started.activityId, k.run.id)
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), result.started)
        XCTAssertEqual(try liveSessions(k).count, 2)
    }

    func testStopAndStartWithNothingRunningJustStarts() throws {
        let k = try makeKit()
        let result = try k.timer.stopAndStart(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        XCTAssertNil(result.stopped)
        XCTAssertTrue(result.started.isRunning)
    }

    func testStopAndStartWithAnInvalidChoiceLeavesTheOldOneRunning() throws {
        let k = try makeKit()
        let old = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        XCTAssertThrowsError(try k.timer.stopAndStart(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id, activityId: k.lecture.id)))
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), old)
        XCTAssertEqual(try liveSessions(k), [old])
    }

    func testStopAndStartIsAtomicWhenTheSecondStepFails() throws {
        let k = try makeKit(now: 100)
        let old = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        // Make the database refuse the *insert* of the new session, after the old one has been ended
        // in the same transaction.
        try k.r.db.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_new_workout BEFORE INSERT ON sessions
                WHEN NEW.category_id = '\(k.p.workout.id.uuidString)'
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }
        k.r.clock.set(900)
        XCTAssertThrowsError(try k.timer.stopAndStart(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id)))
        let running = try k.timer.runningSession(for: k.p.user.id)
        XCTAssertEqual(running, old, "the old session is still running, with no end time")
        XCTAssertEqual(try liveSessions(k), [old])
    }

    // MARK: Notes

    func testSetNoteOnAStoppedSessionAndEditItLater() throws {
        let k = try makeKit(now: 100)
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(200)
        let stopped = try k.timer.stop(userId: k.p.user.id)
        k.r.clock.set(250)
        let noted = try k.timer.setNote(userId: k.p.user.id, sessionId: stopped.id, note: "  Chapter 3 \n")
        XCTAssertEqual(noted.note, "Chapter 3", "trimmed")
        XCTAssertEqual(noted.updatedAt, 250)
        XCTAssertEqual(noted.endAt, 200, "adding a note never moves the end time")
        k.r.clock.set(900)
        let edited = try k.timer.setNote(userId: k.p.user.id, sessionId: stopped.id, note: "Chapters 3 and 4")
        XCTAssertEqual(edited.note, "Chapters 3 and 4")
        XCTAssertEqual(edited.updatedAt, 900)
    }

    func testBlankNoteClearsIt() throws {
        let k = try makeKit()
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let s = try k.timer.stop(userId: k.p.user.id)
        _ = try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "x")
        XCTAssertNil(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "   ").note)
        XCTAssertNil(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: nil).note)
    }

    func testSettingTheSameNoteAgainDoesNotBumpUpdatedAt() throws {
        let k = try makeKit(now: 10)
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let s = try k.timer.stop(userId: k.p.user.id)
        XCTAssertEqual(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: nil), s, "skip = no change at all")
        k.r.clock.set(20)
        _ = try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "a")
        k.r.clock.set(30)
        XCTAssertEqual(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "a ").updatedAt, 20)
    }

    func testNoteOnTheRunningSessionIsAllowed() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let noted = try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "warm-up")
        XCTAssertTrue(noted.isRunning)
        XCTAssertEqual(noted.note, "warm-up")
    }

    func testNoteLengthLimit() throws {
        let k = try makeKit()
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let s = try k.timer.stop(userId: k.p.user.id)
        XCTAssertNoThrow(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: String(repeating: "a", count: 2_000)))
        XCTAssertThrowsError(try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: String(repeating: "a", count: 2_001))) {
            XCTAssertEqual($0 as? TimerError, .noteTooLong(max: 2_000))
        }
    }

    func testNotesOnAnotherProfilesOrDeletedSessionsAreRefused() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.study.id))
        let theirs = try k.timer.stop(userId: other.user.id)
        XCTAssertThrowsError(try k.timer.setNote(userId: k.p.user.id, sessionId: theirs.id, note: "hi")) {
            XCTAssertEqual($0 as? TimerError, .sessionNotFound)
        }
        var mine = try insertSession(k.r, user: k.p.user, category: k.p.study)
        try k.r.db.writer.write { try mine.softDelete($0, at: 5) }
        XCTAssertThrowsError(try k.timer.setNote(userId: k.p.user.id, sessionId: mine.id, note: "hi"))
    }

    // MARK: Recovery and reading

    func testRunningTimerSurvivesARelaunch() throws {
        // A real file, two separate connections: like killing the app and opening it again.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("daylog.sqlite")
        let clock = FixedClock(1_000)
        var started: Session?
        var userId: UUID?
        do {
            let db = try AppDatabase.onDisk(at: url)
            let user = try UserRepository(database: db, clock: clock).create(name: "Prak")
            let study = try XCTUnwrap(try CategoryRepository(database: db).categories(for: user.id).first)
            started = try TimerService(database: db, clock: clock).start(userId: user.id, StartRequest(categoryId: study.id))
            userId = user.id
        }
        clock.set(1_000 + 5_400)
        let reopened = try AppDatabase.onDisk(at: url)
        let recovered = try TimerService(database: reopened, clock: clock).runningSession(for: try XCTUnwrap(userId))
        XCTAssertEqual(recovered, started)
        XCTAssertEqual(recovered?.duration(now: clock.now()), 5_400, "elapsed is derived from the stored start")
    }

    func testRecentSessionsNewestFirstWithLimitAndNoDeletedOrForeignRows() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let a = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 100, end: 200)
        let b = try insertSession(k.r, user: k.p.user, category: k.p.workout, start: 300, end: 400)
        var gone = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 500, end: 600)
        try k.r.db.writer.write { try gone.softDelete($0, at: 700) }
        try insertSession(k.r, user: other.user, category: other.study, start: 800, end: 900)
        let c = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: nil)
        XCTAssertEqual(try k.timer.recentSessions(for: k.p.user.id), [c, b, a])
        XCTAssertEqual(try k.timer.recentSessions(for: k.p.user.id, limit: 2), [c, b])
    }

    func testDetailsIncludeArchivedNames() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.calculus.id)
        let d = try k.timer.details(for: s)
        XCTAssertEqual(d.categoryName, "Study")
        XCTAssertEqual(d.color, "#3340C4")
        XCTAssertEqual(d.icon, "book.fill")
        XCTAssertEqual(d.subjectName, "Calculus")
        XCTAssertEqual(d.activityName, "Lecture")
        XCTAssertEqual(d.title, "Study \u{00B7} Calculus \u{00B7} Lecture")
        XCTAssertEqual(d.id, s.id)
    }

    func testDetailsWithoutSubcategoriesAndForMissingRows() throws {
        let k = try makeKit()
        let plain = Session(userId: k.p.user.id, categoryId: k.p.workout.id, startAt: 1, createdAt: 1)
        XCTAssertEqual(try k.timer.details(for: plain).title, "Workout")
        let orphan = Session(userId: k.p.user.id, categoryId: UUID(), subjectId: UUID(), startAt: 1, createdAt: 1)
        let d = try k.timer.details(for: orphan)
        XCTAssertEqual(d.categoryName, "Unknown")
        XCTAssertEqual(d.color, "#808080")
        XCTAssertNil(d.subjectName)
    }

    // MARK: Last choices (pre-selection)

    func testLastChoicesComeFromTheLatestSessionInThatCategory() throws {
        let k = try makeKit()
        let id = k.p.user.id
        XCTAssertEqual(try k.timer.lastChoices(for: id, categoryId: k.p.study.id), StartRequest(categoryId: k.p.study.id), "nothing yet")
        let physics = try k.r.categories.addSubcategory(userId: id, categoryId: k.p.study.id, kind: .subject, name: "Physics")
        let selfStudy = try k.p.activity("Self-study", in: k.r)
        try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture, start: 100, end: 200)
        try insertSession(k.r, user: k.p.user, category: k.p.study, subject: physics, activity: selfStudy, start: 300, end: 400)
        try insertSession(k.r, user: k.p.user, category: k.p.workout, activity: k.run, start: 500, end: 600)
        XCTAssertEqual(try k.timer.lastChoices(for: id, categoryId: k.p.study.id),
                       StartRequest(categoryId: k.p.study.id, subjectId: physics.id, activityId: selfStudy.id))
        XCTAssertEqual(try k.timer.lastChoices(for: id, categoryId: k.p.workout.id),
                       StartRequest(categoryId: k.p.workout.id, activityId: k.run.id))
    }

    func testLastChoicesDropArchivedOrDeletedItems() throws {
        let k = try makeKit()
        let id = k.p.user.id
        try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture)
        _ = try k.r.categories.archiveSubcategory(userId: id, id: k.calculus.id)
        XCTAssertEqual(try k.timer.lastChoices(for: id, categoryId: k.p.study.id),
                       StartRequest(categoryId: k.p.study.id, activityId: k.lecture.id))
    }

    func testLastChoicesIgnoreDeletedSessionsAndOtherProfiles() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        try insertSession(k.r, user: k.p.user, category: k.p.workout, activity: k.run, start: 100, end: 200)
        var gone = try insertSession(k.r, user: k.p.user, category: k.p.workout, activity: try k.p.activity("Walk", in: k.r), start: 300, end: 400)
        try k.r.db.writer.write { try gone.softDelete($0, at: 500) }
        try insertSession(k.r, user: other.user, category: other.workout, activity: try other.activity("Walk", in: k.r), start: 600, end: 700)
        XCTAssertEqual(try k.timer.lastChoices(for: k.p.user.id, categoryId: k.p.workout.id).activityId, k.run.id)
    }

    // MARK: Small types

    func testStartRequestMatches() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, studyCalculusLecture(k))
        XCTAssertTrue(studyCalculusLecture(k).matches(s))
        XCTAssertFalse(StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id).matches(s))
        XCTAssertFalse(StartRequest(categoryId: k.p.workout.id).matches(s))
    }

    func testEveryTimerErrorHasAMessage() {
        let s = Session(userId: UUID(), categoryId: UUID(), startAt: 1, createdAt: 1)
        let all: [TimerError] = [
            .sessionAlreadyRunning(s), .notRunning, .categoryUnavailable, .invalidSubject,
            .invalidActivity, .sessionNotFound, .noteTooLong(max: 2_000),
        ]
        for e in all { XCTAssertFalse((e.errorDescription ?? "").isEmpty, "\(e)") }
        XCTAssertTrue(TimerError.noteTooLong(max: 2_000).errorDescription!.contains("2000"))
    }
}

final class TimeFormatTests: XCTestCase {
    func testClock() {
        XCTAssertEqual(TimeFormat.clock(0), "0:00:00")
        XCTAssertEqual(TimeFormat.clock(9), "0:00:09")
        XCTAssertEqual(TimeFormat.clock(725), "0:12:05")
        XCTAssertEqual(TimeFormat.clock(3_723), "1:02:03")
        XCTAssertEqual(TimeFormat.clock(27 * 3_600), "27:00:00")
        XCTAssertEqual(TimeFormat.clock(-5), "0:00:00")
    }

    func testShort() {
        XCTAssertEqual(TimeFormat.short(0), "0m")
        XCTAssertEqual(TimeFormat.short(59), "0m")
        XCTAssertEqual(TimeFormat.short(60), "1m")
        XCTAssertEqual(TimeFormat.short(45 * 60 + 59), "45m")
        XCTAssertEqual(TimeFormat.short(3_600), "1h")
        XCTAssertEqual(TimeFormat.short(5_100), "1h 25m")
        XCTAssertEqual(TimeFormat.short(-1), "0m")
    }
}
