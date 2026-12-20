import XCTest
import GRDB
@testable import DayLogCore

private let tz = TimeZone(identifier: "Asia/Tokyo")!

private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Int64 {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!.timeIntervalSince1970)
}

private struct Kit {
    let r: Repos
    let p: SeededProfile
    let goals: GoalService
    let timer: TimerService
    var clock: FixedClock { r.clock }
    var user: UUID { p.user.id }
}

private func makeKit(now: Int64? = nil) throws -> Kit {
    let r = try makeRepos(now: now ?? t(2026, 12, 17, 20))
    let p = try seedProfile(r)
    _ = try r.users.updateSettings(id: p.user.id, UserSettings(timeZoneIdentifier: "Asia/Tokyo"))
    return Kit(r: r, p: p, goals: GoalService(database: r.db, clock: r.clock, fallbackTimeZone: tz),
               timer: TimerService(database: r.db, clock: r.clock))
}

@discardableResult
private func session(_ k: Kit, activity: Subcategory? = nil, subject: Subcategory? = nil,
                     _ start: Int64, _ end: Int64?) throws -> Session {
    try insertSession(k.r, user: k.p.user, category: k.p.study, subject: subject, activity: activity, start: start, end: end)
}

@discardableResult
private func session(_ k: Kit, _ category: Category, _ start: Int64, _ end: Int64?) throws -> Session {
    try insertSession(k.r, user: k.p.user, category: category, start: start, end: end)
}

private func exec(_ k: Kit, _ sql: String, _ arguments: StatementArguments) throws {
    try k.r.db.writer.write { db in try db.execute(sql: sql, arguments: arguments) }
}

private func subject(_ k: Kit, _ name: String) throws -> Subcategory {
    try k.r.categories.addSubcategory(userId: k.user, categoryId: k.p.study.id, kind: .subject, name: name)
}

private func assertGoalError<T>(_ expression: @autoclosure () throws -> T, _ expected: GoalError,
                                file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
        XCTAssertEqual(error as? GoalError, expected, "\(error)", file: file, line: line)
    }
}

/// The goals table (migration v5) and its constraints.
final class GoalDatabaseTests: XCTestCase {
    func testV5CreatesTheGoalsTableAndIndexes() throws {
        let k = try makeKit()
        let (exists, indexes) = try k.r.db.writer.read { db in
            (try db.tableExists("goals"),
             try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'goals' AND name LIKE 'idx_%'"))
        }
        XCTAssertTrue(exists)
        XCTAssertEqual(Set(indexes), ["idx_goals_user", "idx_goals_current"])
        XCTAssertEqual(Migrations.allIdentifiers.last, "v5_goals")
    }

    func testGoalConstraintsRejectBadRows() throws {
        let k = try makeKit()
        let base = Goal(userId: k.user, categoryId: k.p.study.id, metric: .minutes, target: 60, period: .weekly,
                        startAt: 100, createdAt: 100)
        func insert(_ change: (inout Goal) -> Void) throws {
            var g = base
            g.id = UUID()
            g.seriesId = g.id
            change(&g)
            try k.r.db.writer.write { try g.insert($0) }
        }
        XCTAssertConstraintViolation(try insert { $0.target = 0 })
        XCTAssertConstraintViolation(try insert { $0.repeats = false }, "one-off needs an end")
        XCTAssertConstraintViolation(try insert { $0.repeats = false; $0.endAt = 100 }, "end after start")
        XCTAssertConstraintViolation(try insert { $0.effectiveFrom = 200; $0.effectiveTo = 150 })
        let lecture = try k.p.activity("Lecture", in: k.r)
        XCTAssertConstraintViolation(try insert { $0.activityId = lecture.id; $0.subjectId = lecture.id })
        XCTAssertConstraintViolation(try insert { $0.categoryId = UUID() }, "foreign key")
        XCTAssertConstraintViolation(try insert { $0.minSessionSeconds = -1 })
    }

    func testOnlyOneCurrentVersionPerGoal() throws {
        let k = try makeKit()
        let series = UUID()
        func version(from: Int64, to: Int64?, deleted: Int64? = nil) -> Goal {
            Goal(seriesId: series, userId: k.user, categoryId: k.p.study.id, metric: .minutes, target: 60,
                 period: .weekly, startAt: 100, effectiveFrom: from, effectiveTo: to, createdAt: 100, deletedAt: deleted)
        }
        try k.r.db.writer.write { db in
            try version(from: 100, to: 200).insert(db)
            try version(from: 200, to: nil).insert(db)
            try version(from: 300, to: nil, deleted: 400).insert(db)
        }
        XCTAssertConstraintViolation(try k.r.db.writer.write { try version(from: 300, to: nil).insert($0) })
        let bad = Goal(userId: k.user, categoryId: k.p.study.id, metric: .minutes, target: 60, period: .weekly,
                       startAt: 100, createdAt: 100)
        try k.r.db.writer.write { try bad.insert($0) }
        XCTAssertConstraintViolation(try k.r.db.writer.write { db in try db.execute(sql: "UPDATE goals SET metric = 'hours' WHERE id = ?", arguments: [bad.id.uuidString]) })
        XCTAssertConstraintViolation(try k.r.db.writer.write { db in try db.execute(sql: "UPDATE goals SET period = 'yearly' WHERE id = ?", arguments: [bad.id.uuidString]) })
        XCTAssertConstraintViolation(try k.r.db.writer.write { db in try db.execute(sql: "UPDATE goals SET status = 'done' WHERE id = ?", arguments: [bad.id.uuidString]) })
        XCTAssertConstraintViolation(try k.r.db.writer.write { db in try db.execute(sql: "UPDATE goals SET repeats = 2 WHERE id = ?", arguments: [bad.id.uuidString]) })
    }

    func testGoalRoundTripsThroughTheDatabase() throws {
        let k = try makeKit()
        let lecture = try k.p.activity("Lecture", in: k.r)
        let goal = Goal(userId: k.user, categoryId: k.p.study.id, activityId: lecture.id, metric: .sessions, target: 4,
                        period: .monthly, repeats: false, startAt: 100, endAt: 900, status: .paused, createdAt: 100)
        try k.r.db.writer.write { try goal.insert($0) }
        let back = try k.r.db.writer.read { try Goal.fetchOne($0, key: ["id": goal.id.uuidString]) }
        XCTAssertEqual(back, goal)
        XCTAssertEqual(goal.seriesId, goal.id, "a first version names its own series")
        XCTAssertEqual(goal.effectiveFrom, 100)
        let raw = try k.r.db.writer.read { try Row.fetchOne($0, sql: "SELECT id, repeats FROM goals")! }
        XCTAssertEqual(raw["id"] as String, goal.id.uuidString.uppercased())
        XCTAssertEqual(raw["repeats"] as Int, 0)
    }

}

/// Goals (migration v5, GoalService, GoalText, the Goals and New goal controllers, and goal lines on the timer).
/// Now is Thursday 2026-12-17 20:00 in Tokyo; the week runs Monday 14 to Sunday 20.
@MainActor
final class GoalTests: XCTestCase {
    // MARK: Creating and validating

    func testCreateStartsAtTheBeginningOfTheCurrentPeriod() async throws {
        let k = try makeKit()
        let weekly = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        XCTAssertEqual(weekly.startAt, t(2026, 12, 14))
        XCTAssertEqual(weekly.effectiveFrom, weekly.startAt)
        XCTAssertNil(weekly.effectiveTo)
        XCTAssertEqual(weekly.status, .active)
        XCTAssertEqual(weekly.createdAt, t(2026, 12, 17, 20))
        let daily = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, period: .daily))
        XCTAssertEqual(daily.startAt, t(2026, 12, 17))
        let monthly = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, period: .monthly))
        XCTAssertEqual(monthly.startAt, t(2026, 12, 1))
        let oneOff = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false, endAt: t(2027, 1, 1)))
        XCTAssertEqual(oneOff.endAt, t(2027, 1, 1))
        let ignoresEnd = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: true, endAt: t(2027, 1, 1)))
        XCTAssertNil(ignoresEnd.endAt, "repeating goals have no end")
        XCTAssertEqual(try k.goals.goals(for: k.user).map(\.id), [weekly, daily, monthly, oneOff, ignoresEnd].map(\.id))
    }

    func testWeekStartSettingMovesTheWeeklyStart() async throws {
        let k = try makeKit()
        _ = try k.r.users.updateSettings(id: k.user, UserSettings(timeZoneIdentifier: "Asia/Tokyo", weekStartsOn: 1))
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        XCTAssertEqual(goal.startAt, t(2026, 12, 13), "Sunday")
        _ = try k.r.users.updateSettings(id: k.user, UserSettings(timeZoneIdentifier: "Europe/London"))
        let london = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, period: .daily))
        XCTAssertEqual(london.startAt, t(2026, 12, 17) + 9 * 3600, "midnight in London is 09:00 in Tokyo")
    }

    func testValidation() async throws {
        let k = try makeKit()
        let other = try seedProfile(k.r, name: "Rick")
        let lecture = try k.p.activity("Lecture", in: k.r)
        let walk = try k.p.activity("Walk", in: k.r)
        let calculus = try subject(k, "Calculus")
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: other.study.id)), .categoryUnavailable)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: UUID())), .categoryUnavailable)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: walk.id)), .subcategoryUnavailable)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: calculus.id)), .subcategoryUnavailable)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, subjectId: lecture.id)), .subcategoryUnavailable)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: lecture.id, subjectId: calculus.id)), .bothSubcategories)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 0)), .invalidTarget(max: 10_080))
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 10_081)), .invalidTarget(max: 10_080))
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 1_441, period: .daily)), .invalidTarget(max: 1_440))
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, metric: .sessions, target: 101)), .invalidTarget(max: 100))
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false)), .endDateRequired)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false, endAt: t(2026, 12, 17, 20))), .endDateInPast)
        XCTAssertNoThrow(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 10_080)))
        XCTAssertNoThrow(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, metric: .sessions, target: 100)))
        XCTAssertNoThrow(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 44_640, period: .monthly)))
        XCTAssertNoThrow(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 1)))
        XCTAssertNoThrow(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false, endAt: t(2026, 12, 17, 20) + 1)))
        _ = try k.r.categories.archiveSubcategory(userId: k.user, id: lecture.id)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: lecture.id)), .subcategoryUnavailable)
        _ = try k.r.categories.archiveCategory(userId: k.user, id: k.p.workout.id)
        assertGoalError(try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.workout.id)), .categoryUnavailable)
        XCTAssertEqual(GoalError.invalidTarget(max: 100).errorDescription, "Pick a target between 1 and 100.")
        for error in [GoalError.notFound, .categoryUnavailable, .subcategoryUnavailable, .bothSubcategories, .endDateRequired, .endDateInPast] {
            XCTAssertFalse(error.errorDescription?.isEmpty ?? true)
        }
    }

    // MARK: Progress

    func testTimeProgressAddsUpThisWeekOnly() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 600))
        try session(k, t(2026, 12, 13, 23), t(2026, 12, 14, 1))          // 1h inside (crosses Monday midnight)
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 11, 30))       // 2.5h
        try session(k, t(2026, 12, 10, 9), t(2026, 12, 10, 12))           // last week
        try session(k, k.p.workout, t(2026, 12, 16, 9), t(2026, 12, 16, 10)) // other category
        let deleted = try session(k, t(2026, 12, 16, 12), t(2026, 12, 16, 13))
        try exec(k, "UPDATE sessions SET deleted_at = 1 WHERE id = ?", [deleted.id.uuidString])
        let other = try seedProfile(k.r, name: "Rick")
        try insertSession(k.r, user: other.user, category: other.study, start: t(2026, 12, 15, 9), end: t(2026, 12, 15, 10))
        try session(k, t(2026, 12, 17, 19), nil)                           // running 1h so far
        let p = try k.goals.progress(goal)
        XCTAssertEqual(p.window, GoalWindow(start: t(2026, 12, 14), end: t(2026, 12, 21)))
        XCTAssertEqual(p.value, 4 * 3600 + 1800)
        XCTAssertEqual(p.target, 36_000)
        XCTAssertFalse(p.isMet)
        XCTAssertEqual(p.remaining, 36_000 - 16_200)
        XCTAssertEqual(p.fraction, 0.45, accuracy: 0.0001)
        k.clock.advance(by: 1800)
        XCTAssertEqual(try k.goals.progress(goal).value, 5 * 3600, "the running session counts to now")
        try session(k, t(2026, 12, 20, 23), t(2026, 12, 21, 2))            // 1h inside (crosses Sunday midnight)
        XCTAssertEqual(try k.goals.progress(goal).value, 6 * 3600)
        let lastWeek = try k.goals.progress(goal, at: t(2026, 12, 14) - 1)
        XCTAssertEqual(lastWeek.window, GoalWindow(start: t(2026, 12, 14), end: t(2026, 12, 21)),
                       "before the goal started: its first period")
        XCTAssertEqual(lastWeek.value, 6 * 3600)
    }

    func testProgressIsMetAndFractionCapsAtOne() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60))
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 10))
        var p = try k.goals.progress(goal)
        XCTAssertTrue(p.isMet, "exactly the target counts as met")
        XCTAssertEqual(p.remaining, 0)
        XCTAssertEqual(p.fraction, 1)
        try session(k, t(2026, 12, 15, 11), t(2026, 12, 15, 12))
        p = try k.goals.progress(goal)
        XCTAssertEqual(p.fraction, 1)
        XCTAssertEqual(p.remaining, 0)
        XCTAssertEqual(GoalProgress(goal: goal, window: p.window, value: 5, target: 0).fraction, 0)
    }

    func testSubCategoryGoalsCountOnlyTheirSessions() async throws {
        let k = try makeKit()
        let lecture = try k.p.activity("Lecture", in: k.r)
        let test = try k.p.activity("Test", in: k.r)
        let calculus = try subject(k, "Calculus")
        let physics = try subject(k, "Physics")
        let byActivity = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: lecture.id))
        let bySubject = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, subjectId: calculus.id))
        try session(k, activity: lecture, subject: calculus, t(2026, 12, 15, 9), t(2026, 12, 15, 10))
        try session(k, activity: test, subject: calculus, t(2026, 12, 15, 11), t(2026, 12, 15, 11, 30))
        try session(k, activity: lecture, subject: physics, t(2026, 12, 15, 13), t(2026, 12, 15, 13, 15))
        try session(k, t(2026, 12, 15, 14), t(2026, 12, 15, 14, 5))
        XCTAssertEqual(try k.goals.progress(byActivity).value, 3600 + 900)
        XCTAssertEqual(try k.goals.progress(bySubject).value, 3600 + 1800)
        XCTAssertTrue(byActivity.counts(categoryId: k.p.study.id, subjectId: nil, activityId: lecture.id))
        XCTAssertFalse(byActivity.counts(categoryId: k.p.study.id, subjectId: nil, activityId: nil))
        XCTAssertFalse(byActivity.counts(categoryId: k.p.workout.id, subjectId: nil, activityId: lecture.id))
        XCTAssertFalse(bySubject.counts(categoryId: k.p.study.id, subjectId: physics.id, activityId: lecture.id))
    }

    func testSessionGoalsCountSessionsOfTenMinutesThatStartInThePeriod() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.workout.id, metric: .sessions, target: 4))
        try session(k, k.p.workout, t(2026, 12, 15, 7), t(2026, 12, 15, 7, 10))        // exactly 10 min: counts
        try session(k, k.p.workout, t(2026, 12, 15, 8), t(2026, 12, 15, 8, 9, 59))     // too short
        try session(k, k.p.workout, t(2026, 12, 13, 23, 30), t(2026, 12, 14, 0, 30))   // started last week
        try session(k, k.p.workout, t(2026, 12, 16, 7), t(2026, 12, 16, 8))            // counts
        XCTAssertEqual(try k.goals.progress(goal).value, 2)
        XCTAssertEqual(try k.goals.progress(goal).target, 4)
        try session(k, k.p.workout, t(2026, 12, 17, 19, 55), nil)                       // running 5 min
        XCTAssertEqual(try k.goals.progress(goal).value, 2)
        k.clock.advance(by: 300)
        XCTAssertEqual(try k.goals.progress(goal).value, 3, "a running session counts once it reaches 10 minutes")
    }

    func testDailyAndMonthlyWindows() async throws {
        let k = try makeKit()
        let daily = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, period: .daily))
        let monthly = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 600, period: .monthly))
        try session(k, t(2026, 12, 16, 23), t(2026, 12, 17, 1))
        try session(k, t(2026, 11, 30, 23), t(2026, 12, 1, 2))
        XCTAssertEqual(try k.goals.progress(daily).window, GoalWindow(start: t(2026, 12, 17), end: t(2026, 12, 18)))
        XCTAssertEqual(try k.goals.progress(daily).value, 3600)
        XCTAssertEqual(try k.goals.progress(monthly).window, GoalWindow(start: t(2026, 12, 1), end: t(2027, 1, 1)))
        XCTAssertEqual(try k.goals.progress(monthly).value, 4 * 3600)
        XCTAssertEqual(GoalService.periodRange(.weekly, containing: t(2026, 12, 20, 23), timeZone: tz, weekStartsOn: 2),
                       GoalWindow(start: t(2026, 12, 14), end: t(2026, 12, 21)))
    }

    // MARK: History

    func testHistoryShowsTheLastFourWeeksOldestFirst() async throws {
        let k = try makeKit(now: t(2026, 11, 3, 12))    // a Tuesday, 6+ weeks back
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 120))
        XCTAssertEqual(goal.startAt, t(2026, 11, 2))
        // Weeks starting Nov 16, 23, 30, Dec 7: 2h, 1h, 3h, 0h. Earlier weeks: 5h.
        try session(k, t(2026, 11, 4, 9), t(2026, 11, 4, 14))
        try session(k, t(2026, 11, 17, 9), t(2026, 11, 17, 11))
        try session(k, t(2026, 11, 24, 9), t(2026, 11, 24, 10))
        try session(k, t(2026, 12, 1, 9), t(2026, 12, 1, 12))
        k.clock.set(t(2026, 12, 17, 20))
        XCTAssertEqual(try k.goals.history(goal, count: 0), [])
        let history = try k.goals.history(goal)
        XCTAssertEqual(history.map(\.window.start), [t(2026, 11, 16), t(2026, 11, 23), t(2026, 11, 30), t(2026, 12, 7)])
        XCTAssertEqual(history.map(\.value), [7200, 3600, 10_800, 0])
        XCTAssertEqual(history.map(\.isMet), [true, false, true, false])
        XCTAssertEqual(GoalText.footnote(goal, history: history, now: k.clock.now(), timeZone: tz, weekStartsOn: 2),
                       "Hit 2 of last 4 weeks")
        let all = try k.goals.history(goal, count: 10)
        XCTAssertEqual(all.count, 6, "stops at the week the goal started")
        XCTAssertEqual(all.first?.window.start, t(2026, 11, 2))
        XCTAssertEqual(all.first?.value, 5 * 3600)
    }

    func testHistoryOfNewGoals() async throws {
        let k = try makeKit(now: t(2026, 12, 9, 12))
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60))
        XCTAssertEqual(try k.goals.history(goal), [], "nothing finished yet")
        XCTAssertEqual(GoalText.footnote(goal, history: [], now: k.clock.now(), timeZone: tz, weekStartsOn: 2), "First week")
        try session(k, t(2026, 12, 9, 9), t(2026, 12, 9, 10))
        k.clock.set(t(2026, 12, 17, 20))
        let history = try k.goals.history(goal)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(GoalText.footnote(goal, history: history, now: k.clock.now(), timeZone: tz, weekStartsOn: 2),
                       "Hit 1 of last week")
    }

    // MARK: Editing (versions), status and delete

    func testChangingTheTargetMakesANewVersionAndKeepsPastWeeks() async throws {
        let k = try makeKit(now: t(2026, 12, 2, 12))
        let first = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 120))
        try session(k, t(2026, 12, 2, 9), t(2026, 12, 2, 11))    // met 2h that week
        k.clock.set(t(2026, 12, 17, 20))
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 12))  // 3h this week
        var draft = GoalDraft(first)
        draft.target = 240
        let second = try k.goals.update(userId: k.user, seriesId: first.seriesId, draft)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(second.seriesId, first.seriesId)
        XCTAssertEqual(second.effectiveFrom, t(2026, 12, 17, 20))
        XCTAssertEqual(second.startAt, first.startAt)
        XCTAssertEqual(second.createdAt, t(2026, 12, 17, 20))
        let versions = try k.goals.versions(userId: k.user, seriesId: first.seriesId)
        XCTAssertEqual(versions.map(\.target), [120, 240])
        XCTAssertEqual(versions.first?.effectiveTo, t(2026, 12, 17, 20))
        XCTAssertEqual(versions.first?.updatedAt, t(2026, 12, 17, 20))
        XCTAssertEqual(try k.goals.goals(for: k.user).map(\.id), [second.id], "only the current version is listed")
        let now = try k.goals.progress(second)
        XCTAssertEqual(now.target, 4 * 3600)
        XCTAssertFalse(now.isMet)
        let history = try k.goals.history(second)
        XCTAssertEqual(history.map(\.target), [7200, 7200], "past weeks keep the 2h target")
        XCTAssertEqual(history.map(\.isMet), [true, false])
    }

    func testChangingThePeriodMovesTheStartBackIfNeeded() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, period: .daily))
        var draft = GoalDraft(goal)
        draft.period = .monthly
        let monthly = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        XCTAssertEqual(monthly.startAt, t(2026, 12, 1))
        draft.period = .daily
        k.clock.advance(by: 1)
        let daily = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        XCTAssertEqual(daily.startAt, t(2026, 12, 1), "never moves forward")
    }

    func testEachMeasureChangeMakesAVersion() async throws {
        let k = try makeKit()
        let lecture = try k.p.activity("Lecture", in: k.r)
        let calculus = try subject(k, "Calculus")
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        let changes: [(inout GoalDraft) -> Void] = [
            { $0.activityId = lecture.id },
            { $0.activityId = nil; $0.subjectId = calculus.id },
            { $0.subjectId = nil },
            { $0.metric = .sessions; $0.target = 4 },
            { $0.target = 5 },
            { $0.period = .monthly },
            { $0.categoryId = k.p.workout.id },
        ]
        var draft = GoalDraft(goal)
        for (index, change) in changes.enumerated() {
            k.clock.advance(by: 10)
            change(&draft)
            _ = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
            XCTAssertEqual(try k.goals.versions(userId: k.user, seriesId: goal.seriesId).count, index + 2)
        }
    }

    func testRepeatAndEndChangesEditInPlace() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        var draft = GoalDraft(goal)
        XCTAssertEqual(try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft), goal, "no change: untouched")
        k.clock.advance(by: 60)
        draft.repeats = false
        draft.endAt = t(2027, 1, 11)
        let oneOff = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        XCTAssertEqual(oneOff.id, goal.id)
        XCTAssertEqual(oneOff.endAt, t(2027, 1, 11))
        XCTAssertFalse(oneOff.repeats)
        XCTAssertEqual(oneOff.updatedAt, goal.updatedAt + 60)
        draft.endAt = t(2027, 1, 18)
        XCTAssertEqual(try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft).endAt, t(2027, 1, 18), "only the end changed")
        draft.repeats = true
        let back = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        XCTAssertNil(back.endAt)
        XCTAssertTrue(back.repeats)
        XCTAssertEqual(try k.goals.versions(userId: k.user, seriesId: goal.seriesId).count, 1)
        assertGoalError(try k.goals.update(userId: k.user, seriesId: UUID(), draft), .notFound)
        draft.target = 0
        assertGoalError(try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft), .invalidTarget(max: 10_080))
    }

    func testAnEndedOneOffGoalCanStillBeEditedWithoutMovingItsEnd() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false, endAt: t(2026, 12, 19)))
        k.clock.set(t(2026, 12, 30))
        var draft = GoalDraft(goal)
        draft.target = 300
        XCTAssertEqual(try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft).target, 300)
        draft.endAt = t(2026, 12, 20)
        assertGoalError(try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft), .endDateInPast)
    }

    func testTwoEditsInOneSecondLeaveNoEmptyVersion() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        var draft = GoalDraft(goal)
        draft.target = 300
        _ = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        draft.target = 360
        let last = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        let versions = try k.goals.versions(userId: k.user, seriesId: goal.seriesId)
        XCTAssertEqual(versions.map(\.target), [600, 360], "the 5h version lasted no time at all")
        XCTAssertEqual(last.effectiveFrom, t(2026, 12, 17, 20))
        let raw = try rawCount(k.r.db, "SELECT COUNT(*) FROM goals")
        XCTAssertEqual(raw, 3, "it is still stored")
    }

    func testPauseResumeArchiveAndDelete() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        k.clock.advance(by: 5)
        let paused = try k.goals.setStatus(userId: k.user, seriesId: goal.seriesId, .paused)
        XCTAssertEqual(paused.status, .paused)
        XCTAssertEqual(paused.id, goal.id, "status changes don't make versions")
        XCTAssertEqual(paused.updatedAt, goal.updatedAt + 5)
        k.clock.advance(by: 5)
        XCTAssertEqual(try k.goals.setStatus(userId: k.user, seriesId: goal.seriesId, .paused).updatedAt, paused.updatedAt, "no-op")
        XCTAssertEqual(try k.goals.setStatus(userId: k.user, seriesId: goal.seriesId, .archived).status, .archived)
        XCTAssertEqual(try k.goals.setStatus(userId: k.user, seriesId: goal.seriesId, .active).status, .active)
        var draft = GoalDraft(goal)
        draft.target = 60
        _ = try k.goals.update(userId: k.user, seriesId: goal.seriesId, draft)
        try k.goals.delete(userId: k.user, seriesId: goal.seriesId)
        XCTAssertEqual(try k.goals.goals(for: k.user), [])
        XCTAssertEqual(try rawCount(k.r.db, "SELECT COUNT(*) FROM goals WHERE deleted_at IS NULL"), 0, "every version")
        XCTAssertEqual(try rawCount(k.r.db, "SELECT COUNT(*) FROM goals"), 2, "soft delete")
        assertGoalError(try k.goals.delete(userId: k.user, seriesId: goal.seriesId), .notFound)
        assertGoalError(try k.goals.setStatus(userId: k.user, seriesId: goal.seriesId, .paused), .notFound)
        let other = try seedProfile(k.r, name: "Rick")
        let theirs = try k.goals.create(userId: other.user.id, GoalDraft(categoryId: other.study.id))
        assertGoalError(try k.goals.delete(userId: k.user, seriesId: theirs.seriesId), .notFound)
        XCTAssertEqual(try k.goals.goals(for: other.user.id).count, 1)
    }

    // MARK: One-off goals

    func testOneOffGoalsRunUntilTheirEnd() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 120, repeats: false, endAt: t(2027, 1, 11)))
        XCTAssertEqual(GoalText.schedule(goal, timeZone: tz), "Until Jan 10")
        XCTAssertEqual(GoalText.footnote(goal, history: [], now: k.clock.now(), timeZone: tz, weekStartsOn: 2),
                       "One-off goal, 4 weeks left")
        XCTAssertEqual(GoalText.periodsLeft(goal, now: t(2027, 1, 5), timeZone: tz, weekStartsOn: 2), 1)
        XCTAssertFalse(goal.hasEnded(at: t(2027, 1, 11) - 1))
        XCTAssertTrue(goal.hasEnded(at: t(2027, 1, 11)))
        // A mid-week end cuts the last window.
        let short = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, repeats: false, endAt: t(2026, 12, 19)))
        try session(k, t(2026, 12, 18, 9), t(2026, 12, 18, 10))
        try session(k, t(2026, 12, 19, 9), t(2026, 12, 19, 10))
        k.clock.set(t(2026, 12, 25))
        let last = try k.goals.progress(short)
        XCTAssertEqual(last.window, GoalWindow(start: t(2026, 12, 14), end: t(2026, 12, 19)), "an ended goal shows its last period")
        XCTAssertEqual(last.value, 3600)
        XCTAssertEqual(GoalText.footnote(short, history: [], now: k.clock.now(), timeZone: tz, weekStartsOn: 2), "Ended Dec 18")
        XCTAssertEqual(GoalText.periodsLeft(short, now: k.clock.now(), timeZone: tz, weekStartsOn: 2), 0)
        XCTAssertEqual(GoalText.periodsLeft(Goal(userId: k.user, categoryId: k.p.study.id, metric: .minutes, target: 1,
                                                 period: .weekly, startAt: 0, createdAt: 0),
                                            now: 0, timeZone: tz, weekStartsOn: 2), 0, "repeating")
        XCTAssertNil(GoalService.window(for: short, containing: t(2026, 12, 19), timeZone: tz, weekStartsOn: 2))
        XCTAssertNil(GoalService.window(for: short, containing: t(2026, 12, 14) - 1, timeZone: tz, weekStartsOn: 2))
        XCTAssertNotNil(GoalService.window(for: short, containing: t(2026, 12, 14), timeZone: tz, weekStartsOn: 2))
        XCTAssertEqual(GoalService.anchor(short, now: t(2026, 12, 1)), short.startAt, "before the start: its first moment")
        XCTAssertEqual(GoalService.anchor(short, now: t(2026, 12, 19)), t(2026, 12, 19) - 1)
        XCTAssertEqual(GoalService.anchor(short, now: t(2026, 12, 18)), t(2026, 12, 18))
    }

    // MARK: What a session counts toward

    func testCountingListsActiveUnfinishedMatchingGoals() async throws {
        let k = try makeKit()
        let lecture = try k.p.activity("Lecture", in: k.r)
        let test = try k.p.activity("Test", in: k.r)
        let study = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        let lectures = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, activityId: lecture.id, metric: .sessions, target: 3))
        let paused = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        _ = try k.goals.setStatus(userId: k.user, seriesId: paused.seriesId, .paused)
        _ = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.workout.id))
        let ending = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, repeats: false, endAt: t(2026, 12, 18)))
        try session(k, activity: lecture, t(2026, 12, 15, 9), t(2026, 12, 15, 10))
        let forLecture = try k.goals.counting(userId: k.user, categoryId: k.p.study.id, subjectId: nil, activityId: lecture.id)
        XCTAssertEqual(forLecture.map(\.goal.id), [study.id, lectures.id, ending.id])
        XCTAssertEqual(forLecture.map(\.added), [0, 0, 0])
        XCTAssertEqual(forLecture.map(\.progress.value), [3600, 1, 3600])
        XCTAssertEqual(forLecture.map(\.name), ["Study", "Lecture", "Study"])
        XCTAssertEqual(forLecture.first?.color, k.p.study.color)
        XCTAssertEqual(forLecture.first?.title, "Study, 10 h a week")
        XCTAssertEqual(forLecture.first?.id, study.seriesId)
        let forTest = try k.goals.counting(userId: k.user, categoryId: k.p.study.id, subjectId: nil, activityId: test.id)
        XCTAssertEqual(forTest.map(\.goal.id), [study.id, ending.id])
        k.clock.set(t(2026, 12, 18))
        XCTAssertEqual(try k.goals.counting(userId: k.user, categoryId: k.p.study.id, subjectId: nil, activityId: test.id).map(\.goal.id),
                       [study.id], "ended goals drop out")
    }

    func testImpactOfAStoppedSession() async throws {
        let k = try makeKit()
        let study = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        let sessions = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, metric: .sessions, target: 4))
        let daily = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 60, period: .daily))
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 16))
        let s = try session(k, t(2026, 12, 16, 23), t(2026, 12, 17, 0, 42))
        let impact = try k.goals.impact(of: s)
        XCTAssertEqual(impact.map(\.goal.id), [study.id, sessions.id, daily.id])
        XCTAssertEqual(impact.map(\.added), [6120, 1, 2520], "the daily goal only gets today's 42 minutes")
        XCTAssertEqual(impact.map(\.progress.value), [7 * 3600 + 6120, 2, 2520] as [Int64])
        XCTAssertEqual(GoalText.impact(impact[0]), "+1h 42m, now 8h 42m of 10h")
        XCTAssertEqual(GoalText.impact(impact[1]), "+1 session, now 2 of 4 sessions")
        let tiny = try session(k, t(2026, 12, 17, 19), t(2026, 12, 17, 19, 5))
        let tinyImpact = try k.goals.impact(of: tiny)
        XCTAssertEqual(tinyImpact[1].added, 0)
        XCTAssertEqual(GoalText.impact(tinyImpact[1]), "Under 10 min, so not counted as a session")
        let workout = try session(k, k.p.workout, t(2026, 12, 17, 18), t(2026, 12, 17, 19))
        XCTAssertEqual(try k.goals.impact(of: workout), [])
        var gone = s
        gone.deletedAt = 1
        XCTAssertEqual(GoalService.contribution(of: gone, to: study, in: GoalWindow(start: 0, end: .max), now: 0), 0)
        let lastWeek = try session(k, t(2026, 12, 10, 9), t(2026, 12, 10, 10))
        XCTAssertEqual(try k.goals.impact(of: lastWeek).map(\.added), [0, 0, 0], "outside the current periods")
    }

    // MARK: Cascades

    func testDeletesCascadeToGoals() async throws {
        let k = try makeKit()
        let calculus = try subject(k, "Calculus")
        let physics = try subject(k, "Physics")
        let onCalculus = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, subjectId: calculus.id))
        let onPhysics = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, subjectId: physics.id))
        let onStudy = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        let onWorkout = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.workout.id))
        try k.r.categories.deleteSubcategory(userId: k.user, id: calculus.id)
        XCTAssertEqual(try k.goals.goals(for: k.user).map(\.id), [onPhysics.id, onStudy.id, onWorkout.id])
        try k.r.categories.deleteCategory(userId: k.user, id: k.p.workout.id)
        XCTAssertEqual(try k.goals.goals(for: k.user).map(\.id), [onPhysics.id, onStudy.id])
        let other = try seedProfile(k.r, name: "Rick")
        let theirs = try k.goals.create(userId: other.user.id, GoalDraft(categoryId: other.study.id))
        try k.r.users.softDelete(id: k.user)
        XCTAssertEqual(try rawCount(k.r.db, "SELECT COUNT(*) FROM goals WHERE deleted_at IS NULL"), 1)
        XCTAssertEqual(try k.goals.goals(for: other.user.id).map(\.id), [theirs.id])
        _ = onCalculus
    }

    // MARK: Text

    func testGoalText() async throws {
        XCTAssertEqual(GoalText.shortTarget(minutes: 600), "10 h")
        XCTAssertEqual(GoalText.shortTarget(minutes: 90), "1.5 h")
        XCTAssertEqual(GoalText.shortTarget(minutes: 60), "1 h")
        XCTAssertEqual(GoalText.shortTarget(minutes: 45), "45 min")
        XCTAssertEqual(GoalText.hours(30), "0.5")
        XCTAssertEqual(GoalText.hours(61), "1")
        XCTAssertEqual(GoalText.amount(.minutes, 60), "1 hour")
        XCTAssertEqual(GoalText.amount(.minutes, 600), "10 hours")
        XCTAssertEqual(GoalText.amount(.minutes, 150), "2.5 hours")
        XCTAssertEqual(GoalText.amount(.minutes, 30), "30 minutes")
        XCTAssertEqual(GoalText.amount(.minutes, 1), "1 minute")
        XCTAssertEqual(GoalText.amount(.sessions, 1), "1 session")
        XCTAssertEqual(GoalText.amount(.sessions, 4), "4 sessions")
        let id = UUID()
        func goal(_ metric: GoalMetric, _ target: Int, _ period: GoalPeriod) -> Goal {
            Goal(userId: id, categoryId: id, metric: metric, target: target, period: period, startAt: 0, createdAt: 0)
        }
        XCTAssertEqual(GoalText.title(goal(.minutes, 600, .weekly), name: "Study"), "Study, 10 h a week")
        XCTAssertEqual(GoalText.title(goal(.sessions, 4, .weekly), name: "Workout"), "Workout, 4 sessions a week")
        XCTAssertEqual(GoalText.target(goal(.minutes, 45, .daily)), "45 min a day")
        XCTAssertEqual(GoalText.target(goal(.sessions, 1, .monthly)), "1 session a month")
        XCTAssertEqual(GoalText.schedule(goal(.minutes, 60, .daily), timeZone: tz), "Repeats daily")
        XCTAssertEqual(GoalText.schedule(goal(.minutes, 60, .monthly), timeZone: tz), "Repeats monthly")
        let g = goal(.minutes, 600, .weekly)
        let w = GoalWindow(start: 0, end: 1)
        XCTAssertEqual(GoalText.progress(GoalProgress(goal: g, window: w, value: 25_320, target: 36_000)), "7h 2m of 10h")
        XCTAssertEqual(GoalText.progress(GoalProgress(goal: goal(.sessions, 4, .weekly), window: w, value: 3, target: 4)), "3 of 4 sessions")
        XCTAssertEqual(GoalText.progress(GoalProgress(goal: goal(.sessions, 1, .weekly), window: w, value: 0, target: 1)), "0 of 1 session")
        XCTAssertEqual(GoalText.sentence(name: "Study", GoalDraft(categoryId: id), timeZone: tz), "Study 10 hours every week")
        XCTAssertEqual(GoalText.sentence(name: "Lecture", GoalDraft(categoryId: id, metric: .sessions, target: 1, period: .daily), timeZone: tz),
                       "Lecture 1 session every day")
        XCTAssertEqual(GoalText.sentence(name: "Study", GoalDraft(categoryId: id, repeats: false, endAt: t(2027, 2, 11)), timeZone: tz),
                       "Study 10 hours a week until Feb 10")
        XCTAssertEqual(GoalText.sentence(name: "Study", GoalDraft(categoryId: id, repeats: false), timeZone: tz), "Study 10 hours a week")
        XCTAssertEqual(GoalText.weekNote(weekStartsOn: 2), "Weeks run Monday to Sunday.")
        XCTAssertEqual(GoalText.weekNote(weekStartsOn: 1), "Weeks run Sunday to Saturday.")
        XCTAssertEqual(GoalText.weekNote(weekStartsOn: 7), "Weeks run Saturday to Friday.")
        XCTAssertEqual(GoalText.weekNote(weekStartsOn: 0), "Weeks run Monday to Sunday.")
        XCTAssertEqual(GoalText.shortDate(t(2027, 2, 10, 23, 59), timeZone: tz), "Feb 10")
        XCTAssertEqual(GoalPeriod.weekly.title, "Weekly")
        XCTAssertEqual(GoalPeriod.daily.noun, "day")
        XCTAssertEqual(GoalPeriod.monthly.noun, "month")
        let monthlyHistory = [GoalProgress(goal: goal(.minutes, 60, .monthly), window: w, value: 3600, target: 3600)]
        XCTAssertEqual(GoalText.footnote(goal(.minutes, 60, .monthly), history: monthlyHistory + monthlyHistory, now: 0, timeZone: tz, weekStartsOn: 2),
                       "Hit 2 of last 2 months")
        XCTAssertEqual(GoalText.footnote(goal(.minutes, 60, .daily), history: [], now: 0, timeZone: tz, weekStartsOn: 2), "First day")
        var oneDay = goal(.minutes, 60, .daily)
        oneDay.repeats = false
        oneDay.endAt = t(2026, 12, 18)
        XCTAssertEqual(GoalText.footnote(oneDay, history: [], now: t(2026, 12, 17, 20), timeZone: tz, weekStartsOn: 2), "One-off goal, 1 day left")
    }

    // MARK: Goals screen

    func testGoalsControllerTabsAndRows() async throws {
        let k = try makeKit(now: t(2026, 12, 2, 12))
        let study = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        try session(k, t(2026, 12, 2, 9), t(2026, 12, 2, 11))
        k.clock.set(t(2026, 12, 17, 20))
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 16, 2))
        let workout = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.workout.id, metric: .sessions, target: 4))
        let oneOff = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id, target: 120, repeats: false, endAt: t(2027, 2, 11)))
        let c = GoalsController(userId: k.user, goals: k.goals, clock: k.clock)
        XCTAssertTrue(c.load())
        XCTAssertEqual(c.tab, .active)
        XCTAssertEqual(c.visibleRows.map(\.id), [study.seriesId, workout.seriesId, oneOff.seriesId])
        let row = try XCTUnwrap(c.visibleRows.first)
        XCTAssertEqual(row.title, "Study, 10 h a week")
        XCTAssertEqual(row.detail, "7h 2m of 10h \u{00B7} Repeats weekly")
        XCTAssertEqual(row.footnote, "Hit 0 of last 2 weeks")
        XCTAssertEqual(row.history.count, 2)
        XCTAssertEqual(row.name, "Study")
        XCTAssertEqual(row.color, k.p.study.color)
        XCTAssertEqual(c.visibleRows[1].detail, "0 of 4 sessions \u{00B7} Repeats weekly")
        XCTAssertEqual(c.visibleRows[1].footnote, "First week")
        XCTAssertEqual(c.visibleRows[2].detail, "7h 2m of 2h \u{00B7} Until Feb 10")
        XCTAssertEqual(c.visibleRows[2].footnote, "One-off goal, 9 weeks left", "this week and 8 more")
        XCTAssertTrue(c.pause(workout.seriesId))
        XCTAssertTrue(c.archive(study.seriesId))
        XCTAssertEqual(c.activeRows.map(\.id), [oneOff.seriesId])
        c.tab = .paused
        XCTAssertEqual(c.visibleRows.map(\.id), [workout.seriesId])
        XCTAssertEqual(c.rows(in: .past).map(\.id), [study.seriesId])
        XCTAssertTrue(c.resume(workout.seriesId))
        XCTAssertEqual(c.visibleRows, [])
        k.clock.set(t(2027, 2, 11))
        XCTAssertEqual(c.rows(in: .past).map(\.id), [study.seriesId, oneOff.seriesId], "ended one-off goals are past")
        XCTAssertTrue(c.delete(study.seriesId))
        XCTAssertEqual(c.rows.count, 2)
        XCTAssertFalse(c.delete(study.seriesId))
        XCTAssertEqual(c.errorMessage, GoalError.notFound.errorDescription)
        XCTAssertFalse(c.pause(UUID()))
        XCTAssertTrue(c.load())
        XCTAssertNil(c.errorMessage)
        XCTAssertEqual(GoalsController.Tab.allCases.map(\.id), ["Active", "Paused", "Past"])
        var paused = workout
        paused.status = .paused
        paused.repeats = false
        paused.endAt = 10
        XCTAssertEqual(GoalsController.tab(for: paused, now: 10), .past, "ended beats paused")
        XCTAssertEqual(GoalsController.tab(for: paused, now: 9), .paused)
    }

    // MARK: New goal screen

    func testNewGoalDefaultsAndChoices() async throws {
        let k = try makeKit()
        let calculus = try subject(k, "Calculus")
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        XCTAssertEqual(c.targetNumber, "")
        XCTAssertEqual(c.targetUnit, "")
        XCTAssertEqual(c.summary, "")
        XCTAssertEqual(c.renewLabel, "Renew every week")
        XCTAssertTrue(c.load())
        XCTAssertEqual(c.categories.map(\.name), ["Study", "Workout"])
        XCTAssertEqual(c.subcategories.map(\.name), ["Lecture", "Self-study", "Test", "Calculus"], "activities, then subjects")
        XCTAssertEqual(c.draft, GoalDraft(categoryId: k.p.study.id))
        XCTAssertEqual(c.targetNumber, "10")
        XCTAssertEqual(c.targetUnit, "hours")
        XCTAssertEqual(c.summary, "Study 10 hours every week")
        XCTAssertEqual(c.weekNote, "Weeks run Monday to Sunday.")
        XCTAssertEqual(c.timeZone.identifier, "Asia/Tokyo")
        let lecture = try k.p.activity("Lecture", in: k.r)
        c.selectSubcategory(lecture.id)
        XCTAssertEqual(c.draft?.activityId, lecture.id)
        XCTAssertNil(c.draft?.subjectId)
        XCTAssertEqual(c.selectedSubcategoryId, lecture.id)
        XCTAssertEqual(c.summary, "Lecture 10 hours every week")
        c.selectSubcategory(calculus.id)
        XCTAssertEqual(c.draft?.subjectId, calculus.id)
        XCTAssertNil(c.draft?.activityId)
        XCTAssertEqual(c.selectedSubcategoryId, calculus.id)
        c.selectSubcategory(nil)
        XCTAssertNil(c.selectedSubcategoryId)
        c.selectSubcategory(lecture.id)
        XCTAssertFalse(c.selectCategory(k.p.study.id), "already selected")
        XCTAssertEqual(c.draft?.activityId, lecture.id)
        XCTAssertTrue(c.selectCategory(k.p.workout.id))
        XCTAssertNil(c.selectedSubcategoryId, "sub-category resets")
        XCTAssertEqual(c.subcategories.map(\.name), ["Walk", "Run", "Strength training"])
        XCTAssertEqual(c.summary, "Workout 10 hours every week")
    }

    func testNewGoalStepperMetricAndPeriod() async throws {
        let k = try makeKit()
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        c.increment(); c.decrement(); c.setMetric(.sessions); c.setPeriod(.daily); c.setRepeats(false); c.setEndDay(0); c.selectSubcategory(nil)
        XCTAssertNil(c.draft, "nothing happens before load")
        c.load()
        c.increment()
        XCTAssertEqual(c.draft?.target, 630)
        XCTAssertEqual(c.targetNumber, "10.5")
        for _ in 0..<40 { c.decrement() }
        XCTAssertEqual(c.draft?.target, 30, "never below half an hour")
        XCTAssertEqual(c.targetNumber, "0.5")
        c.increment()
        XCTAssertEqual(c.targetUnit, "hour")
        c.setMetric(.sessions)
        XCTAssertEqual(c.draft?.target, 4)
        XCTAssertEqual(c.targetUnit, "sessions")
        XCTAssertEqual(c.targetNumber, "4")
        c.setMetric(.sessions)
        XCTAssertEqual(c.draft?.target, 4)
        for _ in 0..<10 { c.decrement() }
        XCTAssertEqual(c.draft?.target, 1)
        XCTAssertEqual(c.targetUnit, "session")
        for _ in 0..<200 { c.increment() }
        XCTAssertEqual(c.draft?.target, 100)
        c.setPeriod(.daily)
        XCTAssertEqual(c.draft?.target, 100, "a session target is kept")
        c.setMetric(.minutes)
        XCTAssertEqual(c.draft?.target, 60, "daily default")
        c.setPeriod(.monthly)
        XCTAssertEqual(c.draft?.target, 2400)
        XCTAssertEqual(c.renewLabel, "Renew every month")
        c.setPeriod(.monthly)
        c.setPeriod(.weekly)
        XCTAssertEqual(c.draft?.target, 600)
        for _ in 0..<400 { c.increment() }
        XCTAssertEqual(c.draft?.target, 10_080, "a week has 168 hours")
        c.setPeriod(.daily)
        XCTAssertEqual(c.draft?.target, 60)
    }

    func testNewGoalOneOffDates() async throws {
        let k = try makeKit()
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        c.load()
        c.setRepeats(true)
        XCTAssertNil(c.draft?.endAt)
        c.setRepeats(false)
        XCTAssertEqual(c.draft?.endAt, t(2026, 12, 21), "ends with this week")
        XCTAssertEqual(c.summary, "Study 10 hours a week until Dec 20")
        c.setEndDay(t(2027, 2, 10, 15))
        XCTAssertEqual(c.draft?.endAt, t(2027, 2, 11))
        c.setPeriod(.monthly)
        XCTAssertEqual(c.draft?.endAt, t(2027, 1, 1), "the default end follows the period")
        c.setRepeats(false)
        c.setRepeats(true)
        XCTAssertNil(c.draft?.endAt)
        c.setPeriod(.daily)
        XCTAssertNil(c.draft?.endAt)
    }

    func testNewGoalSavesAndEdits() async throws {
        let k = try makeKit()
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        c.load()
        XCTAssertTrue(c.save())
        let saved = try XCTUnwrap(c.saved)
        XCTAssertEqual(try k.goals.goals(for: k.user).map(\.id), [saved.id])
        let edit = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock, editing: saved)
        edit.load()
        XCTAssertEqual(edit.draft, GoalDraft(saved))
        edit.increment()
        k.clock.advance(by: 1)
        XCTAssertTrue(edit.save())
        XCTAssertEqual(edit.saved?.seriesId, saved.seriesId)
        XCTAssertEqual(edit.saved?.target, 630)
        XCTAssertEqual(try k.goals.goals(for: k.user).count, 1)
        edit.setRepeats(false)
        edit.setEndDay(t(2026, 12, 1))
        XCTAssertFalse(edit.save())
        XCTAssertEqual(edit.errorMessage, GoalError.endDateInPast.errorDescription)
        try k.goals.delete(userId: k.user, seriesId: saved.seriesId)
        edit.setEndDay(t(2027, 1, 1))
        XCTAssertFalse(edit.save())
        XCTAssertEqual(edit.errorMessage, GoalError.notFound.errorDescription)
    }

    func testNewGoalWithNoCategories() async throws {
        let k = try makeKit()
        _ = try k.r.categories.archiveCategory(userId: k.user, id: k.p.study.id)
        _ = try k.r.categories.archiveCategory(userId: k.user, id: k.p.workout.id)
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        XCTAssertTrue(c.load())
        XCTAssertNil(c.draft)
        XCTAssertEqual(c.subcategories, [])
        XCTAssertFalse(c.selectCategory(k.p.study.id))
        XCTAssertFalse(c.save())
        XCTAssertEqual(c.errorMessage, GoalError.categoryUnavailable.errorDescription)
    }

    func testNewGoalWeekNoteFollowsTheSetting() async throws {
        let k = try makeKit()
        _ = try k.r.users.updateSettings(id: k.user, UserSettings(weekStartsOn: 1))
        let c = NewGoalController(userId: k.user, goals: k.goals, categories: k.r.categories, clock: k.clock)
        c.load()
        XCTAssertEqual(c.weekNote, "Weeks run Sunday to Saturday.")
        XCTAssertEqual(c.timeZone, tz, "no time zone set: the phone's")
    }

    // MARK: Start, Active and Session complete

    func testTimerShowsGoalsOnStartRunningAndStop() async throws {
        let k = try makeKit()
        let goal = try k.goals.create(userId: k.user, GoalDraft(categoryId: k.p.study.id))
        try session(k, t(2026, 12, 15, 9), t(2026, 12, 15, 16, 20))
        let c = TimerController(userId: k.user, timer: k.timer, categories: k.r.categories, clock: k.clock, goals: k.goals)
        c.load()
        XCTAssertEqual(c.draftGoals, [])
        XCTAssertEqual(c.runningGoals, [])
        XCTAssertEqual(c.stoppedGoals, [])
        c.beginStart(categoryId: k.p.study.id)
        XCTAssertEqual(c.draftGoals.map(\.goal.id), [goal.id])
        XCTAssertEqual(c.draftGoals.first.map { GoalText.progress($0.progress) }, "7h 20m of 10h")
        XCTAssertTrue(c.startDraft())
        k.clock.advance(by: 42 * 60)
        XCTAssertEqual(c.runningGoals.first?.progress.value, (7 * 60 + 62) * 60)
        XCTAssertTrue(c.stop())
        let stopped = try XCTUnwrap(c.stoppedGoals.first)
        XCTAssertEqual(GoalText.impact(stopped), "+42m, now 8h 2m of 10h")
        c.skipNote()
        XCTAssertEqual(c.stoppedGoals, [])
        c.beginStart(categoryId: k.p.workout.id)
        XCTAssertEqual(c.draftGoals, [], "workout counts toward nothing")
        let plain = TimerController(userId: k.user, timer: k.timer, categories: k.r.categories, clock: k.clock)
        plain.load()
        plain.beginStart(categoryId: k.p.study.id)
        XCTAssertEqual(plain.draftGoals, [], "no goal service: no lines")
    }

    func testEnvironmentBuildsTheGoalScreens() async throws {
        let env = try AppEnvironment.inMemory(clock: FixedClock(t(2026, 12, 17, 20)))
        let user = try env.users.create(name: "Prak")
        let newGoal = env.newGoalController(for: user)
        XCTAssertNotNil(newGoal.draft, "loaded")
        XCTAssertTrue(newGoal.save())
        let goals = env.goalsController(for: user)
        XCTAssertEqual(goals.rows.count, 1)
        let edit = env.newGoalController(for: user, editing: newGoal.saved)
        XCTAssertEqual(edit.editing, newGoal.saved)
        let timer = env.timerController(for: user)
        let study = try XCTUnwrap(try env.categories.categories(for: user.id).first)
        timer.beginStart(categoryId: study.id)
        XCTAssertEqual(timer.draftGoals.count, 1, "the environment hands the goal service to the timer")
    }
}
