import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 5: the check-in rules in `TimerService` (pure database logic, no notifications).
/// Times: a session starts at S = 10_000 with the default 30-minute interval, so check-in n is due at S + n * 1800.
final class CheckInRuleTests: XCTestCase {
    private let S: Int64 = 10_000
    private let I: Int64 = 1_800

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let p: SeededProfile
    }

    private func makeKit() throws -> Kit {
        let r = try makeRepos(now: S)
        let p = try seedProfile(r)
        return Kit(r: r, timer: TimerService(database: r.db, clock: r.clock), p: p)
    }

    @discardableResult
    private func startStudy(_ k: Kit) throws -> Session {
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
    }

    private func reload(_ k: Kit, _ id: UUID) throws -> Session {
        try XCTUnwrap(try k.r.db.writer.read { try Session.fetchOne($0, key: ["id": id.uuidString]) })
    }

    private func reconcile(_ k: Kit, at t: Int64, opening: Bool = false, enabled: Bool = true) throws -> Session? {
        k.r.clock.set(t)
        return try k.timer.reconcile(userId: k.p.user.id, userIsOpeningApp: opening, checkInsEnabled: enabled)
    }

    // MARK: Unanswered rule: boundaries around T and T + interval

    func testBeforeTheFirstCheckInNothingHappens() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + I - 1, opening: true))
        XCTAssertEqual(try reload(k, s.id), s, "no write at all")
    }

    func testAtTheDueTimeTheCheckInIsWaitingNotEnded() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + I))
        XCTAssertTrue(try reload(k, s.id).isRunning)
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 0)
    }

    func testOneSecondBeforeTheWindowEndsStillRunning() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + 2 * I - 1))
        XCTAssertTrue(try reload(k, s.id).isRunning)
    }

    func testExactlyAtTheEndOfTheWindowStillRunning() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + 2 * I), "the plan ends a session only when now > T + interval")
        XCTAssertTrue(try reload(k, s.id).isRunning)
    }

    func testOneSecondAfterTheWindowTheSessionEndsAtTheCheckInTime() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        let ended = try XCTUnwrap(try reconcile(k, at: S + 2 * I + 1))
        XCTAssertEqual(ended.id, s.id)
        XCTAssertEqual(ended.endAt, S + I, "ends at exactly the first unanswered check-in's due time")
        XCTAssertEqual(ended.endReason, .unansweredCheckIn)
        XCTAssertEqual(ended.updatedAt, S + 2 * I + 1)
        XCTAssertEqual(try reload(k, s.id), ended)
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
    }

    func testDaysLaterItStillEndsAtTheFirstUnansweredCheckIn() throws {
        let k = try makeKit()
        try startStudy(k)
        XCTAssertEqual(try reconcile(k, at: S + 3 * 86_400)?.endAt, S + I)
    }

    func testSeveralAnsweredThenOneIgnored() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        for n in 1...3 {
            k.r.clock.set(S + Int64(n) * I + 60)  // answered a minute after each check-in
            XCTAssertEqual(try k.timer.answerCheckIn(sessionId: s.id, checkIn: n), .answered(try reload(k, s.id)))
        }
        // Check-in 4 (due S + 4I) is ignored.
        XCTAssertNil(try reconcile(k, at: S + 5 * I))
        let ended = try XCTUnwrap(try reconcile(k, at: S + 5 * I + 1))
        XCTAssertEqual(ended.endAt, S + 4 * I)
        XCTAssertEqual(ended.checkInsAnswered, 3)
        XCTAssertEqual(ended.duration(now: 0), 4 * I, "2 hours")
    }

    func testReconcileIsIdempotent() throws {
        let k = try makeKit()
        try startStudy(k)
        let first = try XCTUnwrap(try reconcile(k, at: S + 2 * I + 1))
        XCTAssertNil(try reconcile(k, at: S + 2 * I + 1))
        XCTAssertNil(try reconcile(k, at: S + 9 * I))
        XCTAssertEqual(try reload(k, first.id), first, "a second run changes nothing")
    }

    func testCustomIntervalUsesItsOwnWindow() throws {
        let k = try makeKit()
        k.timer.checkInInterval = 60
        let s = try startStudy(k)
        XCTAssertEqual(s.checkInInterval, 60)
        XCTAssertNil(try reconcile(k, at: S + 120))
        XCTAssertEqual(try reconcile(k, at: S + 121)?.endAt, S + 60)
    }

    func testChangingTheIntervalSettingDoesNotRewriteRunningSessions() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.timer.checkInInterval = 60
        XCTAssertNil(try reconcile(k, at: S + 600))
        XCTAssertEqual(try reload(k, s.id).checkInInterval, I)
    }

    // MARK: Opening the app answers a due check-in

    func testOpeningTheAppInsideTheWindowAnswers() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + I + 600, opening: true))
        let after = try reload(k, s.id)
        XCTAssertTrue(after.isRunning)
        XCTAssertEqual(after.checkInsAnswered, 1)
        XCTAssertEqual(after.nextCheckInAt, S + 2 * I)
        XCTAssertEqual(after.updatedAt, S + I + 600)
    }

    func testOpeningTheAppAtTheDueSecondAnswers() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        _ = try reconcile(k, at: S + I, opening: true)
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 1)
    }

    func testOpeningTheAppOneSecondBeforeTheWindowEndsAnswers() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        _ = try reconcile(k, at: S + 2 * I - 1, opening: true)
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 1)
    }

    func testOpeningTheAppAtTheWindowsLastSecondDoesNotAnswerTwice() throws {
        // At S + 2I check-in 1's window closes and check-in 2 becomes due: nothing is answered (and nothing ends).
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + 2 * I, opening: true))
        XCTAssertNil(try reconcile(k, at: S + 2 * I, opening: true))
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 0)
    }

    func testOpeningTheAppAfterTheWindowDoesNotSaveTheSession() throws {
        let k = try makeKit()
        try startStudy(k)
        XCTAssertEqual(try reconcile(k, at: S + 2 * I + 1, opening: true)?.endAt, S + I)
    }

    func testOpeningTheAppRepeatedlyAnswersOnlyOnce() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        _ = try reconcile(k, at: S + I + 10, opening: true)
        _ = try reconcile(k, at: S + I + 20, opening: true)
        _ = try reconcile(k, at: S + I + 30, opening: true)
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 1)
    }

    // MARK: Notifications off

    func testWithCheckInsOffTheTimerNeverAutoEnds() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        XCTAssertNil(try reconcile(k, at: S + 10 * I + 5, enabled: false))
        let after = try reload(k, s.id)
        XCTAssertTrue(after.isRunning)
        XCTAssertEqual(after.checkInsAnswered, 10, "every check-in that would have been shown counts as answered")
    }

    func testTurningCheckInsOnLaterDoesNotEndTheSessionRetroactively() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        _ = try reconcile(k, at: S + 5 * I, enabled: false)
        XCTAssertNil(try reconcile(k, at: S + 5 * I + 10, enabled: true))
        XCTAssertTrue(try reload(k, s.id).isRunning)
        XCTAssertEqual(try reload(k, s.id).nextCheckInAt, S + 6 * I, "the next real check-in is in the future")
    }

    // MARK: "Still going" from a notification

    func testStillGoingAnswersAndMovesTheNextCheckIn() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.r.clock.set(S + I + 5)
        guard case .answered(let after) = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1) else { return XCTFail() }
        XCTAssertEqual(after.checkInsAnswered, 1)
        XCTAssertEqual(after.nextCheckInAt, S + 2 * I)
        XCTAssertEqual(try reload(k, s.id), after)
    }

    func testAnsweringLateButInsideTheWindowCounts() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.r.clock.set(S + 2 * I)  // the last second of the window
        guard case .answered = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1) else { return XCTFail() }
        XCTAssertNil(try reconcile(k, at: S + 2 * I + 1), "check-in 2 is now due, with its own window")
    }

    func testAnsweringAfterTheWindowEndsTheSessionAtTheCheckIn() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.r.clock.set(S + 2 * I + 1)
        guard case .autoEnded(let ended) = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1) else { return XCTFail() }
        XCTAssertEqual(ended.endAt, S + I)
        XCTAssertEqual(ended.endReason, .unansweredCheckIn)
    }

    func testDuplicateEarlyStaleAndUnknownAnswersAreIgnored() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.r.clock.set(S + I - 1)
        XCTAssertEqual(try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1), .ignored, "not due yet")
        k.r.clock.set(S + I + 1)
        XCTAssertEqual(try k.timer.answerCheckIn(sessionId: s.id, checkIn: 2), .ignored, "wrong number")
        guard case .answered = try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1) else { return XCTFail() }
        XCTAssertEqual(try k.timer.answerCheckIn(sessionId: s.id, checkIn: 1), .ignored, "second tap")
        XCTAssertEqual(try reload(k, s.id).checkInsAnswered, 1)
        XCTAssertEqual(try k.timer.answerCheckIn(sessionId: UUID(), checkIn: 1), .ignored)
        try k.timer.stop(userId: k.p.user.id)
        k.r.clock.set(S + 2 * I + 1)
        XCTAssertEqual(try k.timer.answerCheckIn(sessionId: s.id, checkIn: 2), .ignored, "session stopped")
    }

    // MARK: "Stop" from a notification

    func testStopActionEndsThatSessionAtTheTap() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        k.r.clock.set(S + I + 42)
        let stopped = try XCTUnwrap(try k.timer.stop(sessionId: s.id))
        XCTAssertEqual(stopped.endAt, S + I + 42)
        XCTAssertEqual(stopped.endReason, .manual)
    }

    func testStaleStopNeverStopsANewerTimer() throws {
        let k = try makeKit()
        let old = try startStudy(k)
        k.r.clock.set(S + 100)
        try k.timer.stop(userId: k.p.user.id)
        let newer = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        XCTAssertNil(try k.timer.stop(sessionId: old.id))
        XCTAssertNil(try k.timer.stop(sessionId: UUID()))
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), newer)
    }

    // MARK: All profiles

    func testReconcileAllEndsEveryProfilesExpiredSessionButNeverAnswers() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let mine = try startStudy(k)
        k.r.clock.set(S + I)
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.workout.id))
        k.r.clock.set(S + 2 * I + 1)
        let ended = try k.timer.reconcileAll(checkInsEnabled: true)
        XCTAssertEqual(ended.map(\.id), [mine.id])
        XCTAssertEqual(try reload(k, theirs.id).checkInsAnswered, 0, "their check-in is due, not answered by anyone")
        XCTAssertTrue(try reload(k, theirs.id).isRunning)
        XCTAssertEqual(try k.timer.allRunningSessions(), [try reload(k, theirs.id)])
    }

    func testReconcileOnlyTouchesTheGivenProfile() throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.study.id))
        XCTAssertNil(try reconcile(k, at: S + 9 * I))
        XCTAssertTrue(try reload(k, theirs.id).isRunning)
    }

    // MARK: Edit end time

    func testEditEndTimeAfterAnAutoEnd() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        _ = try reconcile(k, at: S + 2 * I + 1)
        k.r.clock.set(S + 3 * I)
        let edited = try k.timer.setEndTime(userId: k.p.user.id, sessionId: s.id, endAt: S + 1_200)
        XCTAssertEqual(edited.endAt, S + 1_200)
        XCTAssertEqual(edited.endReason, .unansweredCheckIn, "History can still flag it")
        XCTAssertEqual(edited.updatedAt, S + 3 * I)
        XCTAssertEqual(try k.timer.setEndTime(userId: k.p.user.id, sessionId: s.id, endAt: S + 1_200), edited, "no-op")
    }

    func testEditEndTimeValidation() throws {
        let k = try makeKit()
        let s = try startStudy(k)
        let id = k.p.user.id
        XCTAssertThrowsError(try k.timer.setEndTime(userId: id, sessionId: s.id, endAt: S + 10)) {
            XCTAssertEqual($0 as? TimerError, .invalidEndTime, "still running")
        }
        k.r.clock.set(S + 500)
        try k.timer.stop(userId: id)
        XCTAssertThrowsError(try k.timer.setEndTime(userId: id, sessionId: s.id, endAt: S - 1)) {
            XCTAssertEqual($0 as? TimerError, .invalidEndTime, "before the start")
        }
        XCTAssertThrowsError(try k.timer.setEndTime(userId: id, sessionId: s.id, endAt: S + 501)) {
            XCTAssertEqual($0 as? TimerError, .invalidEndTime, "in the future")
        }
        XCTAssertEqual(try k.timer.setEndTime(userId: id, sessionId: s.id, endAt: S).endAt, S, "zero length is allowed")
        XCTAssertEqual(try k.timer.setEndTime(userId: id, sessionId: s.id, endAt: S + 500).endAt, S + 500, "now is allowed")
        let other = try seedProfile(k.r, name: "Anu")
        XCTAssertThrowsError(try k.timer.setEndTime(userId: other.user.id, sessionId: s.id, endAt: S + 100)) {
            XCTAssertEqual($0 as? TimerError, .sessionNotFound)
        }
    }

    func testEveryNewErrorHasAMessage() {
        XCTAssertFalse((TimerError.invalidEndTime.errorDescription ?? "").isEmpty)
    }
}
