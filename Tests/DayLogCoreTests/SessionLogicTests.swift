import XCTest
@testable import DayLogCore

/// Pure time arithmetic on `Session`. No database involved.
final class SessionLogicTests: XCTestCase {

    private func session(start: Int64 = 1_000, end: Int64? = nil, interval: Int64 = 1_800, answered: Int = 0) -> Session {
        Session(
            userId: UUID(), categoryId: UUID(),
            startAt: start, endAt: end, endReason: end == nil ? nil : .manual,
            checkInInterval: interval, checkInsAnswered: answered,
            createdAt: start
        )
    }

    func testIsRunningDependsOnlyOnEndAt() {
        XCTAssertTrue(session(end: nil).isRunning)
        XCTAssertFalse(session(end: 2_000).isRunning)
    }

    func testDurationOfRunningSessionUsesNow() {
        let s = session(start: 1_000)
        XCTAssertEqual(s.duration(now: 1_000), 0)
        XCTAssertEqual(s.duration(now: 1_450), 450)
    }

    func testDurationOfEndedSessionIgnoresNow() {
        let s = session(start: 1_000, end: 2_500)
        XCTAssertEqual(s.duration(now: 2_500), 1_500)
        XCTAssertEqual(s.duration(now: 999_999), 1_500)
    }

    func testFirstCheckInIsDueOneIntervalAfterStart() {
        XCTAssertEqual(session(start: 1_000).nextCheckInAt, 2_800)
    }

    func testNextCheckInAdvancesWithEachAnsweredCheckIn() {
        XCTAssertEqual(session(start: 1_000, answered: 1).nextCheckInAt, 4_600)
        XCTAssertEqual(session(start: 1_000, answered: 2).nextCheckInAt, 6_400)
        XCTAssertEqual(session(start: 1_000, answered: 5).nextCheckInAt, 1_000 + 6 * 1_800)
    }

    func testCheckInDueTimesAreOnAFixedGridFromStart() {
        let s = session(start: 1_000, interval: 600)
        XCTAssertEqual(s.checkInDueAt(1), 1_600)
        XCTAssertEqual(s.checkInDueAt(2), 2_200)
        XCTAssertEqual(s.checkInDueAt(10), 7_000)
    }

    func testCustomIntervalIsRespected() {
        XCTAssertEqual(session(start: 0, interval: 60).nextCheckInAt, 60)
        XCTAssertEqual(session(start: 0, interval: 60, answered: 3).nextCheckInAt, 240)
    }

    func testDefaultIntervalIsThirtyMinutes() {
        XCTAssertEqual(Session.defaultCheckInInterval, 1_800)
        XCTAssertEqual(session().checkInInterval, 1_800)
    }

    func testUpdatedAtDefaultsToCreatedAt() {
        let s = Session(userId: UUID(), categoryId: UUID(), startAt: 5, createdAt: 77)
        XCTAssertEqual(s.updatedAt, 77)
        let u = User(name: "A", createdAt: 9)
        XCTAssertEqual(u.updatedAt, 9)
    }

    func testEndReasonRawValuesMatchTheSchema() {
        XCTAssertEqual(EndReason.manual.rawValue, "manual")
        XCTAssertEqual(EndReason.unansweredCheckIn.rawValue, "unanswered_check_in")
        XCTAssertEqual(SubcategoryKind.subject.rawValue, "subject")
        XCTAssertEqual(SubcategoryKind.activity.rawValue, "activity")
    }
}
