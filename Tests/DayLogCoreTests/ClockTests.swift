import XCTest
@testable import DayLogCore

final class ClockTests: XCTestCase {
    func testFixedClockReturnsStartValue() {
        let clock = FixedClock(1_000)
        XCTAssertEqual(clock.now(), 1_000)
        XCTAssertEqual(clock.now(), 1_000, "Reading must not advance a fixed clock")
    }

    func testFixedClockSetAndAdvance() {
        let clock = FixedClock(1_000)
        clock.advance(by: 1_800)
        XCTAssertEqual(clock.now(), 2_800)
        clock.set(50)
        XCTAssertEqual(clock.now(), 50)
        clock.advance(by: -10)
        XCTAssertEqual(clock.now(), 40)
    }

    func testSystemClockIsCloseToWallClock() {
        let before = Int64(Date().timeIntervalSince1970)
        let value = SystemClock().now()
        let after = Int64(Date().timeIntervalSince1970)
        XCTAssertGreaterThanOrEqual(value, before)
        XCTAssertLessThanOrEqual(value, after)
    }

    func testClockCanBeUsedThroughTheProtocol() {
        let clock: AppClock = FixedClock(777)
        XCTAssertEqual(clock.now(), 777)
    }
}
