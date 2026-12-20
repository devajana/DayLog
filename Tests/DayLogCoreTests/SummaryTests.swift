import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 6: day totals, breakdowns, midnight, daylight saving, time zones, and weeks.
final class SummaryTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!

    /// Epoch seconds for a local wall-clock time.
    private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, in tz: TimeZone? = nil) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz ?? utc
        return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    private struct Kit {
        let r: Repos
        let summaries: SummaryService
        let p: SeededProfile
        let calculus: Subcategory
        let physics: Subcategory
        let lecture: Subcategory
        let selfStudy: Subcategory
        let run: Subcategory
    }

    private func makeKit(now: Int64) throws -> Kit {
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let calc = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        let phys = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Physics")
        return Kit(r: r, summaries: SummaryService(database: r.db, clock: r.clock), p: p, calculus: calc, physics: phys,
                   lecture: try p.activity("Lecture", in: r), selfStudy: try p.activity("Self-study", in: r),
                   run: try p.activity("Run", in: r))
    }

    // MARK: Day ranges

    func testDayRangeIsLocalMidnightToMidnight() {
        let r = SummaryService.dayRange(containing: t(2026, 6, 10, 15, in: kolkata), timeZone: kolkata)
        XCTAssertEqual(r.start, t(2026, 6, 10, in: kolkata))
        XCTAssertEqual(r.end - r.start, 86_400)
        XCTAssertEqual(SummaryService.dayRange(containing: t(2026, 6, 10), timeZone: utc).start, t(2026, 6, 10))
    }

    func testDaylightSavingDaysAre23And25HoursLong() {
        let spring = SummaryService.dayRange(containing: t(2026, 3, 8, 12, in: newYork), timeZone: newYork)
        XCTAssertEqual(spring.end - spring.start, 23 * 3_600)
        let fall = SummaryService.dayRange(containing: t(2026, 11, 1, 12, in: newYork), timeZone: newYork)
        XCTAssertEqual(fall.end - fall.start, 25 * 3_600)
    }

    func testDayStartOffsets() {
        let now = t(2026, 3, 9, 10, in: newYork)
        XCTAssertEqual(SummaryService.dayStart(offset: -1, from: now, timeZone: newYork), t(2026, 3, 8, in: newYork))
        XCTAssertEqual(SummaryService.dayStart(offset: 0, from: now, timeZone: newYork), t(2026, 3, 9, in: newYork))
        XCTAssertEqual(SummaryService.dayStart(offset: 1, from: now, timeZone: newYork), t(2026, 3, 10, in: newYork))
    }

    // MARK: Totals

    func testSingleSession() throws {
        let k = try makeKit(now: t(2026, 6, 10, 20))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10, 25))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10, 12), timeZone: utc)
        XCTAssertEqual(day.total, 85 * 60)
        XCTAssertEqual(day.categories.map(\.name), ["Study"])
        XCTAssertEqual(day.categories[0].seconds, 85 * 60)
        XCTAssertEqual(day.sessions.count, 1)
        XCTAssertEqual(TimeFormat.short(day.total), "1h 25m")
    }

    func testManySessionsInCategoryOrder() throws {
        let k = try makeKit(now: t(2026, 6, 10, 23))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 6, 10, 7), end: t(2026, 6, 10, 8))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 11))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 14), end: t(2026, 6, 10, 14, 30))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.categories.map(\.name), ["Study", "Workout"], "profile's order, not time order")
        XCTAssertEqual(day.categories.map(\.seconds), [9_000, 3_600] as [Int64])
        XCTAssertEqual(day.total, 12_600)
        XCTAssertEqual(day.sessions.map(\.session.startAt), [t(2026, 6, 10, 14), t(2026, 6, 10, 9), t(2026, 6, 10, 7)], "newest first")
    }

    func testReorderedCategoriesFollowTheProfilesOrderNotTheAlphabet() throws {
        let k = try makeKit(now: t(2026, 6, 10, 23))
        try k.r.categories.reorderCategories(userId: k.p.user.id, orderedIds: [k.p.workout.id, k.p.study.id])
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 11))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 6, 10, 7), end: t(2026, 6, 10, 8))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.categories.map(\.name), ["Workout", "Study"])
    }

    func testRunningSessionCountsUpToNow() throws {
        let k = try makeKit(now: t(2026, 6, 10, 10, 40))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 10), end: nil)
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.total, 40 * 60)
        k.r.clock.advance(by: 600)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc).total, 50 * 60)
    }

    func testAutoEndedSessionCountsOnlyUpToItsCheckIn() throws {
        let k = try makeKit(now: t(2026, 6, 10, 8))
        let timer = TimerService(database: k.r.db, clock: k.r.clock)
        try timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 6, 10, 18))
        try timer.reconcile(userId: k.p.user.id, userIsOpeningApp: false, checkInsEnabled: true)
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.total, 1_800, "ended at the first unanswered check-in, 30 minutes in")
        XCTAssertEqual(day.sessions.first?.session.endReason, .unansweredCheckIn)
    }

    func testSessionCrossingMidnightIsSplitBetweenDays() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 22), end: t(2026, 6, 11, 2, 30))
        let first = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        let second = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 11), timeZone: utc)
        XCTAssertEqual(first.total, 2 * 3_600)
        XCTAssertEqual(second.total, 2 * 3_600 + 1_800)
        XCTAssertEqual(first.sessions.count, 1, "listed on both days")
        XCTAssertEqual(second.sessions.count, 1)
    }

    func testRunningSessionCrossingMidnight() throws {
        let k = try makeKit(now: t(2026, 6, 11, 1))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 23), end: nil)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc).total, 3_600)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 11), timeZone: utc).total, 3_600)
    }

    func testSpringForwardDay() throws {
        // 01:00 to 04:00 local on the day clocks jump from 2:00 to 3:00 is two real hours.
        let k = try makeKit(now: t(2026, 3, 9, in: newYork))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 3, 8, 1, in: newYork), end: t(2026, 3, 8, 4, in: newYork))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 3, 8, 23, in: newYork), end: t(2026, 3, 9, 1, in: newYork))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 3, 8, 12, in: newYork), timeZone: newYork)
        XCTAssertEqual(day.end - day.start, 23 * 3_600)
        XCTAssertEqual(day.categories.map(\.seconds), [2 * 3_600, 3_600] as [Int64])
    }

    func testFallBackDay() throws {
        // 00:00 to 03:00 local on the day 2:00 happens twice is four real hours.
        let k = try makeKit(now: t(2026, 11, 2, in: newYork))
        let start = t(2026, 11, 1, 0, in: newYork)
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: start, end: start + 4 * 3_600)
        let day = try k.summaries.day(for: k.p.user.id, containing: start + 3_600, timeZone: newYork)
        XCTAssertEqual(day.end - day.start, 25 * 3_600)
        XCTAssertEqual(day.total, 4 * 3_600)
    }

    func testTheSameSessionsSeenFromAnotherTimeZone() throws {
        // 22:00-23:30 UTC on June 10 is 03:30-05:00 on June 11 in India.
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 22), end: t(2026, 6, 10, 23, 30))
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10, 12), timeZone: utc).total, 5_400)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10, 12, in: kolkata), timeZone: kolkata).total, 0)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 11, 12, in: kolkata), timeZone: kolkata).total, 5_400)
    }

    func testDeletedOtherProfilesAndOtherDaysAreIgnored() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        let other = try seedProfile(k.r, name: "Anu")
        var gone = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        try k.r.db.writer.write { try gone.softDelete($0, at: 1) }
        try insertSession(k.r, user: other.user, category: other.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 11, 0), end: t(2026, 6, 11, 1))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.total, 0)
        XCTAssertEqual(day.sessions, [])
        XCTAssertEqual(day.categories, [])
    }

    func testSessionEndingExactlyAtMidnightBelongsOnlyToThatDay() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 23), end: t(2026, 6, 11))
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc).sessions.count, 1)
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 11), timeZone: utc).sessions.count, 0)
    }

    func testZeroLengthSessionIsListedWithNoTime() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 9))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.sessions.count, 1)
        XCTAssertEqual(day.total, 0)
    }

    func testArchivedCategoryStillShowsItsHistory() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, activity: k.run, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: k.run.id)
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: k.p.workout.id)
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.categories.first?.name, "Workout")
        XCTAssertEqual(day.categories.first?.activities.map(\.name), ["Run"])
        XCTAssertEqual(day.sessions.first?.title, "Workout \u{00B7} Run")
    }

    // MARK: Breakdown

    func testSubjectAndActivityBreakdownMatchesTheRawData() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        let u = k.p.user
        try insertSession(k.r, user: u, category: k.p.study, subject: k.calculus, activity: k.lecture, start: t(2026, 6, 10, 8), end: t(2026, 6, 10, 9))
        try insertSession(k.r, user: u, category: k.p.study, subject: k.calculus, activity: k.selfStudy, start: t(2026, 6, 10, 10), end: t(2026, 6, 10, 10, 30))
        try insertSession(k.r, user: u, category: k.p.study, subject: k.physics, activity: k.lecture, start: t(2026, 6, 10, 11), end: t(2026, 6, 10, 13))
        try insertSession(k.r, user: u, category: k.p.study, start: t(2026, 6, 10, 14), end: t(2026, 6, 10, 14, 15))
        try insertSession(k.r, user: u, category: k.p.workout, activity: k.run, start: t(2026, 6, 10, 18), end: t(2026, 6, 10, 18, 45))
        let day = try k.summaries.day(for: u.id, containing: t(2026, 6, 10), timeZone: utc)
        let study = try XCTUnwrap(day.categories.first { $0.name == "Study" })
        XCTAssertEqual(study.seconds, 3_600 + 1_800 + 7_200 + 900)
        XCTAssertEqual(study.subjects.map(\.name), ["Physics", "Calculus", "No subject"], "largest first")
        XCTAssertEqual(study.subjects.map(\.seconds), [7_200, 5_400, 900] as [Int64])
        XCTAssertEqual(study.activities.map(\.name), ["Lecture", "Self-study", "No activity"])
        XCTAssertEqual(study.activities.map(\.seconds), [10_800, 1_800, 900] as [Int64])
        XCTAssertEqual(study.subjects.reduce(0) { $0 + $1.seconds }, study.seconds)
        XCTAssertEqual(study.activities.reduce(0) { $0 + $1.seconds }, study.seconds)
        XCTAssertNil(study.subjects.last?.id)
        let workout = try XCTUnwrap(day.categories.first { $0.name == "Workout" })
        XCTAssertEqual(workout.subjects, [], "no session there had a subject, so no subject breakdown")
        XCTAssertEqual(workout.activities.map(\.name), ["Run"])
        // Cross-check against SQL straight from the plan.
        let sql = try k.r.db.writer.read { db in
            try Int64.fetchOne(db, sql: """
                SELECT SUM(MIN(COALESCE(end_at, :now), :dayEnd) - MAX(start_at, :dayStart)) FROM sessions
                WHERE user_id = :uid AND deleted_at IS NULL AND start_at < :dayEnd AND COALESCE(end_at, :now) > :dayStart
                """, arguments: ["now": k.r.clock.now(), "dayStart": day.start, "dayEnd": day.end, "uid": u.id.uuidString])
        }
        XCTAssertEqual(sql, day.total)
    }

    func testBreakdownTiesAreSortedByName() throws {
        let k = try makeKit(now: t(2026, 6, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.physics, start: t(2026, 6, 10, 8), end: t(2026, 6, 10, 9))
        try insertSession(k.r, user: k.p.user, category: k.p.study, subject: k.calculus, start: t(2026, 6, 10, 10), end: t(2026, 6, 10, 11))
        let day = try k.summaries.day(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc)
        XCTAssertEqual(day.categories[0].subjects.map(\.name), ["Calculus", "Physics"])
        XCTAssertEqual(day.categories[0].activities, [])
    }

    // MARK: Weeks

    func testWeekStartsOnMondayByDefaultAndAddsUp() throws {
        // Wednesday June 10, 2026.
        let k = try makeKit(now: t(2026, 6, 14, 23))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 8, 9), end: t(2026, 6, 8, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 11))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 6, 14, 23), end: t(2026, 6, 14, 23, 30))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 7, 9), end: t(2026, 6, 7, 10))  // previous Sunday
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc, weekStartsOn: 2)
        XCTAssertEqual(week.start, t(2026, 6, 8))
        XCTAssertEqual(week.end, t(2026, 6, 15))
        XCTAssertEqual(week.days.count, 7)
        XCTAssertEqual(week.days.map(\.total), [3_600, 0, 7_200, 0, 0, 0, 1_800] as [Int64])
        XCTAssertEqual(week.total, week.days.reduce(0) { $0 + $1.total })
        XCTAssertEqual(week.categories.map(\.name), ["Study", "Workout"])
        XCTAssertEqual(week.categories.map(\.seconds), [10_800, 1_800] as [Int64])
    }

    func testWeekStartingSunday() throws {
        let k = try makeKit(now: t(2026, 6, 14))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 7, 9), end: t(2026, 6, 7, 10))
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc, weekStartsOn: 1)
        XCTAssertEqual(week.start, t(2026, 6, 7))
        XCTAssertEqual(week.days.first?.total, 3_600)
    }

    func testDaylightSavingWeekStillHasSevenDays() throws {
        let k = try makeKit(now: t(2026, 3, 9, in: newYork))
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 3, 8, 12, in: newYork), timeZone: newYork, weekStartsOn: 2)
        XCTAssertEqual(week.days.count, 7)
        XCTAssertEqual(week.end - week.start, 7 * 86_400 - 3_600)
        XCTAssertEqual(week.days.map { $0.end - $0.start }.filter { $0 == 23 * 3_600 }.count, 1)
    }

    func testWeekSplitsASessionCrossingMidnight() throws {
        let k = try makeKit(now: t(2026, 6, 14))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 9, 23), end: t(2026, 6, 10, 1))
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 6, 10), timeZone: utc, weekStartsOn: 2)
        XCTAssertEqual(week.days[1].total, 3_600)
        XCTAssertEqual(week.days[2].total, 3_600)
        XCTAssertEqual(week.total, 7_200)
    }
}

final class UserSettingsTests: XCTestCase {
    func testDefaults() {
        let s = UserSettings()
        XCTAssertEqual(s.effectiveWeekStart, 2)
        XCTAssertEqual(s.checkInInterval, 1_800)
        XCTAssertEqual(s.timeZone(fallback: TimeZone(identifier: "Asia/Kolkata")!).identifier, "Asia/Kolkata")
    }

    func testRoundTripAndBrokenJson() {
        let s = UserSettings(timeZoneIdentifier: "Europe/London", weekStartsOn: 1, checkInMinutes: 45)
        XCTAssertEqual(UserSettings.decode(s.encoded()), s)
        XCTAssertEqual(UserSettings.decode("{}"), UserSettings())
        XCTAssertEqual(UserSettings.decode("not json"), UserSettings())
        XCTAssertEqual(UserSettings.decode(#"{"weekStartsOn":1,"somethingNew":true}"#).weekStartsOn, 1, "unknown keys are ignored")
        XCTAssertEqual(s.checkInInterval, 2_700)
        XCTAssertEqual(s.timeZone().identifier, "Europe/London")
    }

    func testOutOfRangeValuesFallBack() {
        XCTAssertEqual(UserSettings(weekStartsOn: 9).effectiveWeekStart, 2)
        XCTAssertEqual(UserSettings(checkInMinutes: 7).checkInInterval, 1_800)
        XCTAssertEqual(UserSettings(timeZoneIdentifier: "Mars/Base").timeZone(fallback: TimeZone(identifier: "Asia/Tokyo")!).identifier, "Asia/Tokyo")
    }

    func testUpdateSettingsValidatesAndSaves() throws {
        let r = try makeRepos(now: 10)
        let user = try r.users.create(name: "Prak")
        r.clock.set(20)
        let saved = try r.users.updateSettings(id: user.id, UserSettings(timeZoneIdentifier: "Asia/Kolkata", weekStartsOn: 1, checkInMinutes: 15))
        XCTAssertEqual(saved.preferences.checkInMinutes, 15)
        XCTAssertEqual(saved.updatedAt, 20)
        XCTAssertEqual(try r.users.find(id: user.id)?.preferences.timeZoneIdentifier, "Asia/Kolkata")
        r.clock.set(30)
        XCTAssertEqual(try r.users.updateSettings(id: user.id, saved.preferences).updatedAt, 20, "no change, no bump")
        XCTAssertThrowsError(try r.users.updateSettings(id: user.id, UserSettings(timeZoneIdentifier: "Mars/Base"))) {
            XCTAssertEqual($0 as? SettingsError, .unknownTimeZone("Mars/Base"))
        }
        XCTAssertThrowsError(try r.users.updateSettings(id: user.id, UserSettings(weekStartsOn: 0))) {
            XCTAssertEqual($0 as? SettingsError, .invalidWeekStart(0))
        }
        XCTAssertThrowsError(try r.users.updateSettings(id: user.id, UserSettings(checkInMinutes: 20))) {
            XCTAssertEqual($0 as? SettingsError, .invalidCheckInMinutes(20))
        }
        XCTAssertThrowsError(try r.users.updateSettings(id: UUID(), UserSettings())) {
            XCTAssertEqual($0 as? UserError, .notFound)
        }
        for e in [SettingsError.unknownTimeZone("x"), .invalidWeekStart(0), .invalidCheckInMinutes(1)] {
            XCTAssertFalse((e.errorDescription ?? "").isEmpty)
        }
    }
}
