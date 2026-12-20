import XCTest
import GRDB
@testable import DayLogCore

@MainActor
final class TodayControllerTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let p: SeededProfile
        let fake: FakeNotifications
        let scheduler: CheckInScheduler

        @MainActor func controller(fallback: TimeZone = TimeZone(identifier: "UTC")!) -> TodayController {
            let c = TodayController(
                userId: p.user.id, summaries: SummaryService(database: r.db, clock: r.clock), timer: timer,
                users: r.users, clock: r.clock, checkIns: scheduler, fallbackTimeZone: fallback
            )
            c.load()
            return c
        }
    }

    private func makeKit(now: Int64) async throws -> Kit {
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let fake = FakeNotifications()
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.refreshPermission()
        return Kit(r: r, timer: timer, p: p, fake: fake, scheduler: scheduler)
    }

    func testShowsTodayByDefault() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 20))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let c = k.controller()
        XCTAssertTrue(c.isToday)
        XCTAssertEqual(c.summary?.total, 3_600)
        XCTAssertEqual(c.summary?.start, t(2026, 6, 10))
        XCTAssertNil(c.errorMessage)
    }

    func testDayNavigationNeverGoesPastToday() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 20))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 9, 30))
        let c = k.controller()
        c.showNextDay()
        XCTAssertTrue(c.isToday, "can't go into the future")
        c.showPreviousDay()
        XCTAssertFalse(c.isToday)
        XCTAssertEqual(c.summary?.start, t(2026, 6, 9))
        XCTAssertEqual(c.summary?.total, 1_800)
        c.showPreviousDay()
        XCTAssertEqual(c.summary?.start, t(2026, 6, 8))
        c.showNextDay()
        c.showNextDay()
        XCTAssertTrue(c.isToday)
        XCTAssertLessThanOrEqual(c.day, k.r.clock.now())
        c.showPreviousDay()
        c.showToday()
        XCTAssertTrue(c.isToday)
        c.show(dayContaining: t(2026, 6, 1, 12))
        XCTAssertEqual(c.summary?.start, t(2026, 6, 1))
        c.show(dayContaining: t(2027, 1, 1))
        XCTAssertTrue(c.isToday, "a future day is clamped to today")
    }

    func testAbandonedTimerIsReconciledBeforeReading() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 8))
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 6, 10, 20))
        let c = k.controller()
        XCTAssertEqual(c.summary?.total, 1_800, "counted only up to the first unanswered check-in")
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
    }

    func testReadingTodayDoesNotCountAsAnsweringACheckIn() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 8))
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 6, 10, 8, 40))
        _ = k.controller()
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id)?.checkInsAnswered, 0)
    }

    func testBeforeThePermissionIsKnownNothingIsReconciled() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 8))
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 6, 10, 20))
        let fresh = CheckInScheduler(timer: k.timer, users: k.r.users, notifications: k.fake, clock: k.r.clock)
        let c = TodayController(userId: k.p.user.id, summaries: SummaryService(database: k.r.db, clock: k.r.clock),
                                timer: k.timer, users: k.r.users, clock: k.r.clock, checkIns: fresh, fallbackTimeZone: utc)
        c.load()
        XCTAssertEqual(c.summary?.total, 12 * 3_600, "shown as running for now; the rules apply once the permission is read")
        XCTAssertNotNil(try k.timer.runningSession(for: k.p.user.id))
    }

    func testUsesTheProfilesTimeZoneSetting() async throws {
        // 22:00-23:30 UTC on June 10 is June 11 in India.
        let k = try await makeKit(now: t(2026, 6, 11, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 22), end: t(2026, 6, 10, 23, 30))
        XCTAssertEqual(k.controller().summary?.total, 0, "UTC: that was yesterday")
        try k.r.users.updateSettings(id: k.p.user.id, UserSettings(timeZoneIdentifier: "Asia/Kolkata"))
        let c = k.controller()
        XCTAssertEqual(c.timeZone.identifier, "Asia/Kolkata")
        XCTAssertEqual(c.summary?.total, 5_400)
    }

    func testFallsBackToThePhonesTimeZone() async throws {
        let k = try await makeKit(now: t(2026, 6, 11, 12))
        let c = k.controller(fallback: TimeZone(identifier: "Europe/Paris")!)
        XCTAssertEqual(c.timeZone.identifier, "Europe/Paris")
    }

    func testEnvironmentBuildsATodayController() async throws {
        let env = try AppEnvironment.inMemory(clock: FixedClock(t(2026, 6, 10, 12)))
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        XCTAssertEqual(env.todayController(for: user).summary?.total, 0)
    }

    func testDatabaseFailureShowsAMessageAndKeepsTheLastDay() async throws {
        let k = try await makeKit(now: t(2026, 6, 10, 20))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let c = k.controller()
        XCTAssertEqual(c.summary?.total, 3_600)
        try await k.r.db.writer.write { db in try db.execute(sql: "ALTER TABLE sessions RENAME TO sessions_gone") }
        let ok = c.load()
        XCTAssertFalse(ok)
        XCTAssertNotNil(c.errorMessage)
        XCTAssertEqual(c.summary?.total, 3_600, "the last good summary stays on screen")
        try await k.r.db.writer.write { db in try db.execute(sql: "ALTER TABLE sessions_gone RENAME TO sessions") }
        XCTAssertTrue(c.load())
        XCTAssertNil(c.errorMessage)
    }
}
