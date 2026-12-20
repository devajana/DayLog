import XCTest
import GRDB
@testable import DayLogCore

private func XCTAssertThrowsEditError<T>(
    _ expression: @autoclosure () throws -> T, _ expected: SessionEditError,
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
        XCTAssertEqual(error as? SessionEditError, expected, "\(error)", file: file, line: line)
    }
}

private func XCTAssertThrowsTimerError<T>(
    _ expression: @autoclosure () throws -> T, _ expected: TimerError,
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
        XCTAssertEqual(error as? TimerError, expected, "\(error)", file: file, line: line)
    }
}

/// M7: editing sessions (times, choices, note), overlaps, delete and undo.
final class SessionEditorTests: XCTestCase {
    private let now: Int64 = 100_000

    private struct Kit {
        let r: Repos
        let p: SeededProfile
        let editor: SessionEditor
        let timer: TimerService
        let calculus: Subcategory
        let lecture: Subcategory
        let selfStudy: Subcategory
        let run: Subcategory
    }

    private func makeKit() throws -> Kit {
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let calculus = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        return Kit(
            r: r, p: p, editor: SessionEditor(database: r.db, clock: r.clock),
            timer: TimerService(database: r.db, clock: r.clock),
            calculus: calculus, lecture: try p.activity("Lecture", in: r), selfStudy: try p.activity("Self-study", in: r),
            run: try p.activity("Run", in: r)
        )
    }

    private func fetch(_ k: Kit, _ id: UUID) throws -> Session {
        try XCTUnwrap(try k.r.db.writer.read { try Session.filter(Column("id") == id.uuidString).fetchOne($0) })
    }

    // MARK: Times

    func testEditStartAndEnd() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        k.r.clock.set(now + 5)
        var edit = SessionEdit(s)
        edit.startAt = 900
        edit.endAt = 2_500
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.startAt, 900)
        XCTAssertEqual(saved.endAt, 2_500)
        XCTAssertEqual(saved.updatedAt, now + 5)
        XCTAssertEqual(try fetch(k, s.id), saved)
    }

    func testEndEqualToStartIsAllowed() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.endAt = 1_000
        XCTAssertEqual(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit).endAt, 1_000)
    }

    func testEndBeforeStartIsRejected() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.startAt = 2_001
        XCTAssertThrowsEditError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .endBeforeStart)
        XCTAssertEqual(try fetch(k, s.id), s, "nothing saved")
    }

    func testTimesInTheFutureAreRejected() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.endAt = now + 1
        XCTAssertThrowsEditError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .endInFuture)
        edit.endAt = now
        XCTAssertNoThrow(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), "now itself is fine")
        edit.startAt = now + 1
        edit.endAt = now + 2
        XCTAssertThrowsEditError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .startInFuture)
    }

    func testFinishedSessionNeedsAnEnd() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.endAt = nil
        XCTAssertThrowsEditError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .missingEnd)
    }

    func testRunningSessionOnlyItsStartCanChange() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        var edit = SessionEdit(s)
        edit.endAt = now
        XCTAssertThrowsEditError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .runningSessionCannotHaveEnd)
        edit.endAt = nil
        edit.startAt = now - 600
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.startAt, now - 600)
        XCTAssertTrue(saved.isRunning)
    }

    func testMovingARunningStartEarlierNeverAutoEndsIt() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        var edit = SessionEdit(s)
        edit.startAt = now - 2 * 3_600 - 60  // 2h01m ago: four check-ins would already be due
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.checkInsAnswered, 4)
        XCTAssertGreaterThan(saved.nextCheckInAt, now, "the next check-in is still ahead")
        XCTAssertEqual(saved.nextCheckInAt, now + 1_740)
        XCTAssertNil(try k.timer.reconcile(userId: k.p.user.id, userIsOpeningApp: false, checkInsEnabled: true))
        XCTAssertTrue(try fetch(k, s.id).isRunning)
    }

    func testMovingARunningStartLaterResetsTheCount() throws {
        let k = try makeKit()
        k.r.clock.set(now - 3_700)
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(now - 1_890)
        _ = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1)
        k.r.clock.set(now - 90)
        _ = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 2)
        k.r.clock.set(now)
        XCTAssertEqual(try fetch(k, s.id).checkInsAnswered, 2)
        var edit = SessionEdit(try fetch(k, s.id))
        edit.startAt = now - 100
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.checkInsAnswered, 0)
        XCTAssertEqual(saved.nextCheckInAt, now - 100 + 1_800)
    }

    func testAutoEndedSessionKeepsItsBadgeAfterEditing() throws {
        let k = try makeKit()
        let s = Session(userId: k.p.user.id, categoryId: k.p.study.id, startAt: 1_000, endAt: 2_800,
                        endReason: .unansweredCheckIn, createdAt: 1_000)
        try k.r.db.writer.write { try s.insert($0) }
        var edit = SessionEdit(s)
        edit.endAt = 2_000
        XCTAssertEqual(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit).endReason, .unansweredCheckIn)
    }

    // MARK: Choices

    func testChangeSubjectActivityAndCategory() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.activityId = k.selfStudy.id
        XCTAssertEqual(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit).activityId, k.selfStudy.id)
        edit = SessionEdit(try fetch(k, s.id))
        edit.categoryId = k.p.workout.id
        edit.subjectId = nil
        edit.activityId = k.run.id
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.categoryId, k.p.workout.id)
        XCTAssertNil(saved.subjectId)
        XCTAssertEqual(saved.activityId, k.run.id)
    }

    func testOldSubjectCannotMoveToAnotherCategory() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.categoryId = k.p.workout.id
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .invalidSubject)
        edit.subjectId = nil
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .invalidActivity)
    }

    func testSubjectAndActivityKindsAreChecked() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.subjectId = k.lecture.id
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .invalidSubject)
        edit.subjectId = nil
        edit.activityId = k.calculus.id
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .invalidActivity)
    }

    func testArchivedChoicesThatAreUnchangedStayValid() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture, start: 1_000, end: 2_000)
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.calculus.id)
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.lecture.id)
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: k.p.study.id)
        var edit = SessionEdit(s)
        edit.note = "fixed a typo"
        let saved = try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(saved.note, "fixed a typo")
        XCTAssertEqual(saved.subjectId, k.calculus.id)
    }

    func testNewArchivedChoicesAreRejected() throws {
        let k = try makeKit()
        let physics = try k.r.categories.addSubcategory(userId: k.p.user.id, categoryId: k.p.study.id, kind: .subject, name: "Physics")
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: physics.id)
        let s = try insertSession(k.r, user: k.p.user, category: k.p.workout, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.categoryId = k.p.study.id
        edit.subjectId = physics.id
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .invalidSubject)
        edit.subjectId = nil
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: k.p.study.id)
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .categoryUnavailable)
    }

    func testAnotherProfilesCategoryIsRejected() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Rick")
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.categoryId = other.study.id
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .categoryUnavailable)
    }

    // MARK: Note and bookkeeping

    func testNoteIsTrimmedAndLimited() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        var edit = SessionEdit(s)
        edit.note = "  chapter 4  \n"
        XCTAssertEqual(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit).note, "chapter 4")
        edit.note = "   "
        XCTAssertNil(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit).note)
        edit.note = String(repeating: "a", count: 2_001)
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit), .noteTooLong(max: 2_000))
    }

    func testSavingWithoutChangesDoesNotTouchUpdatedAt() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        k.r.clock.set(now + 50)
        XCTAssertEqual(try k.editor.save(userId: k.p.user.id, sessionId: s.id, SessionEdit(s)).updatedAt, s.updatedAt)
    }

    func testDeletedOrOtherProfilesSessionsCannotBeEdited() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Rick")
        let theirs = try insertSession(k.r, user: other.user, category: other.study, start: 1_000, end: 2_000)
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: theirs.id, SessionEdit(theirs)), .sessionNotFound)
        XCTAssertThrowsTimerError(try k.editor.session(userId: k.p.user.id, id: theirs.id), .sessionNotFound)
        let mine = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        try k.editor.delete(userId: k.p.user.id, sessionId: mine.id)
        XCTAssertThrowsTimerError(try k.editor.save(userId: k.p.user.id, sessionId: mine.id, SessionEdit(mine)), .sessionNotFound)
        XCTAssertThrowsTimerError(try k.editor.delete(userId: k.p.user.id, sessionId: mine.id), .sessionNotFound)
    }

    func testSessionDetailsIncludeNames() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, activity: k.lecture, start: 1_000, end: 2_000)
        XCTAssertEqual(try k.editor.session(userId: k.p.user.id, id: s.id).title, "Study \u{00B7} Calculus \u{00B7} Lecture")
    }

    // MARK: Overlaps

    func testOverlapsAreFoundButAdjacentSessionsAreNot() throws {
        let k = try makeKit()
        let a = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        let b = try insertSession(k.r, user: k.p.user, category: k.p.workout, start: 3_000, end: 4_000)
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 1_500, end: 3_500).map(\.id), [a.id, b.id])
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 2_000, end: 3_000).map(\.id), [], "touching is fine")
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 1_999, end: 2_000).map(\.id), [a.id])
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 900, end: 4_100, excluding: a.id).map(\.id), [b.id])
    }

    func testOverlapsWithRunningZeroLengthDeletedAndOtherProfiles() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Rick")
        try insertSession(k.r, user: other.user, category: other.study, start: 1_000, end: 2_000)
        let gone = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        try k.editor.delete(userId: k.p.user.id, sessionId: gone.id)
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 0, end: 5_000).count, 0)
        let zero = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_500, end: 1_500)
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: 1_000, end: 2_000).map(\.id), [zero.id])
        k.r.clock.set(now - 1_000)
        let running = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        k.r.clock.set(now)
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: now - 500, end: now - 400).map(\.id), [running.id])
        XCTAssertEqual(try k.editor.overlaps(userId: k.p.user.id, start: now - 500, end: nil, excluding: running.id).count, 0)
    }

    // MARK: Delete and undo

    func testDeleteHidesTheSessionAndUndoBringsItBack() throws {
        let k = try makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        let summaries = SummaryService(database: k.r.db, clock: k.r.clock)
        let utc = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(try summaries.day(for: k.p.user.id, containing: 1_000, timeZone: utc).total, 1_000)
        k.r.clock.set(now + 10)
        let deleted = try k.editor.delete(userId: k.p.user.id, sessionId: s.id)
        XCTAssertEqual(deleted.deletedAt, now + 10)
        XCTAssertEqual(try summaries.day(for: k.p.user.id, containing: 1_000, timeZone: utc).total, 0)
        XCTAssertEqual(try rawCount(k.r.db, "SELECT COUNT(*) FROM sessions"), 1, "soft delete keeps the row")
        k.r.clock.set(now + 20)
        let restored = try k.editor.restore(userId: k.p.user.id, sessionId: s.id)
        XCTAssertNil(restored.deletedAt)
        XCTAssertEqual(restored.updatedAt, now + 20)
        XCTAssertEqual(restored.endAt, 2_000)
        XCTAssertEqual(try summaries.day(for: k.p.user.id, containing: 1_000, timeZone: utc).total, 1_000)
    }

    func testDeletingTheRunningTimerAndUndoingIt() throws {
        let k = try makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        try k.editor.delete(userId: k.p.user.id, sessionId: s.id)
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
        let restored = try k.editor.restore(userId: k.p.user.id, sessionId: s.id)
        XCTAssertTrue(restored.isRunning)
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id)?.id, s.id)
    }

    func testUndoAfterAnotherTimerStartedEndsTheRestoredOne() throws {
        let k = try makeKit()
        k.r.clock.set(now - 600)
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(now - 300)
        try k.editor.delete(userId: k.p.user.id, sessionId: s.id)
        k.r.clock.set(now)
        let newer = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        let restored = try k.editor.restore(userId: k.p.user.id, sessionId: s.id)
        XCTAssertEqual(restored.endAt, now - 300, "ends when it was deleted")
        XCTAssertEqual(restored.endReason, .manual)
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id)?.id, newer.id, "the newer timer keeps running")
    }

    func testRestoreNeedsADeletedSessionOfThisProfile() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Rick")
        let live = try insertSession(k.r, user: k.p.user, category: k.p.study, start: 1_000, end: 2_000)
        XCTAssertThrowsTimerError(try k.editor.restore(userId: k.p.user.id, sessionId: live.id), .sessionNotFound)
        let theirs = try insertSession(k.r, user: other.user, category: other.study, start: 1_000, end: 2_000)
        try k.editor.delete(userId: other.user.id, sessionId: theirs.id)
        XCTAssertThrowsTimerError(try k.editor.restore(userId: k.p.user.id, sessionId: theirs.id), .sessionNotFound)
        XCTAssertThrowsTimerError(try k.editor.restore(userId: k.p.user.id, sessionId: UUID()), .sessionNotFound)
    }

    func testErrorMessagesAreFriendly() {
        let all: [SessionEditError] = [.startInFuture, .endBeforeStart, .endInFuture, .runningSessionCannotHaveEnd, .missingEnd]
        XCTAssertEqual(Set(all.compactMap(\.errorDescription)).count, all.count)
    }
}
