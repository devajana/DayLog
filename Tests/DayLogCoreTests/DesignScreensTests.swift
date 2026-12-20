import XCTest
import GRDB
@testable import DayLogCore

/// Logic behind the screens rebuilt from the Daily Logger designs: + Add subject on the start sheet, Discard on the
/// Session complete sheet, manual entries, the History day strip, session counts, months and the Charts tab.
@MainActor
final class DesignScreensTests: XCTestCase {
    private let tz = TimeZone(identifier: "Asia/Tokyo")!

    private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    private struct Kit {
        let r: Repos
        let p: SeededProfile
        let timer: TimerService
        let editor: SessionEditor
        let summaries: SummaryService
    }

    /// Now is Thursday 2026-12-17 20:00 in Tokyo.
    private func makeKit() throws -> Kit {
        let r = try makeRepos(now: t(2026, 12, 17, 20))
        let p = try seedProfile(r)
        _ = try r.users.updateSettings(id: p.user.id, UserSettings(timeZoneIdentifier: "Asia/Tokyo"))
        return Kit(r: r, p: p, timer: TimerService(database: r.db, clock: r.clock),
                   editor: SessionEditor(database: r.db, clock: r.clock), summaries: SummaryService(database: r.db, clock: r.clock))
    }

    private func timerController(_ k: Kit) -> TimerController {
        let c = TimerController(userId: k.p.user.id, timer: k.timer, categories: k.r.categories, clock: k.r.clock, editor: k.editor)
        c.load()
        return c
    }

    // MARK: Start sheet and Session complete

    func testStartSheetAlwaysHasItsChoicesAndStartWorks() async throws {
        let k = try makeKit()
        let c = timerController(k)
        XCTAssertTrue(c.beginStart(categoryId: k.p.study.id))
        XCTAssertEqual(c.draft?.activities.map(\.name), ["Lecture", "Self-study", "Test"])
        XCTAssertEqual(c.draft?.subjects.count, 0, "no subjects yet: the sheet shows only + Add subject")
        c.draft?.activityId = try k.p.activity("Self-study", in: k.r).id
        XCTAssertTrue(c.startDraft())
        XCTAssertEqual(c.running?.title, "Study \u{00B7} Self-study")
        XCTAssertNil(c.draft, "the sheet closes")
    }

    func testAddSubjectFromTheStartSheetSelectsIt() async throws {
        let k = try makeKit()
        let c = timerController(k)
        c.beginStart(categoryId: k.p.study.id)
        let lecture = try k.p.activity("Lecture", in: k.r)
        c.draft?.activityId = lecture.id
        XCTAssertTrue(c.addSubjectToDraft(name: "  Algorithms "))
        XCTAssertEqual(c.draft?.subjects.map(\.name), ["Algorithms"])
        XCTAssertEqual(c.draft?.subjectId, c.draft?.subjects.first?.id)
        XCTAssertEqual(c.draft?.activityId, lecture.id, "the activity pick is kept")
        XCTAssertFalse(c.addSubjectToDraft(name: "algorithms"), "duplicate")
        XCTAssertNotNil(c.errorMessage)
        XCTAssertEqual(c.draft?.subjects.count, 1)
        c.draft = nil
        XCTAssertFalse(c.addSubjectToDraft(name: "Math"), "no sheet open")
    }

    func testDiscardDeletesTheSessionJustStopped() async throws {
        let k = try makeKit()
        let c = timerController(k)
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 12, 17, 20, 42))
        c.stop()
        let stopped = try XCTUnwrap(c.justStopped)
        XCTAssertTrue(c.discardJustStopped())
        XCTAssertNil(c.justStopped)
        XCTAssertFalse(c.recent.contains { $0.id == stopped.id })
        XCTAssertEqual(try k.summaries.day(for: k.p.user.id, containing: k.r.clock.now(), timeZone: tz).total, 0)
        XCTAssertFalse(c.discardJustStopped(), "nothing left to discard")
        let noEditor = TimerController(userId: k.p.user.id, timer: k.timer, categories: k.r.categories, clock: k.r.clock)
        noEditor.start(StartRequest(categoryId: k.p.study.id))
        noEditor.stop()
        XCTAssertFalse(noEditor.discardJustStopped(), "needs the editor")
    }

    // MARK: Manual entry

    func testManualEntryAddsAFinishedSession() async throws {
        let k = try makeKit()
        let m = ManualEntryController(userId: k.p.user.id, editor: k.editor, categories: k.r.categories, clock: k.r.clock)
        XCTAssertEqual(m.draft.categoryId, k.p.study.id, "first category")
        XCTAssertEqual(m.draft.endAt, k.r.clock.now())
        XCTAssertEqual(m.draft.startAt, k.r.clock.now() - 3_600)
        XCTAssertEqual(m.choices(.activity).map(\.name), ["Lecture", "Self-study", "Test"])
        m.selectCategory(k.p.workout.id)
        XCTAssertEqual(m.choices(.activity).map(\.name), ["Walk", "Run", "Strength training"])
        m.draft.activityId = try k.p.activity("Run", in: k.r).id
        m.draft.note = " Park loop "
        XCTAssertTrue(m.save())
        let saved = try XCTUnwrap(m.saved)
        XCTAssertEqual(saved.endReason, .manual)
        XCTAssertEqual(saved.note, "Park loop")
        XCTAssertEqual(try k.editor.session(userId: k.p.user.id, id: saved.id).title, "Workout \u{00B7} Run")
        XCTAssertEqual(m.categoryChoices.count, 2)
        XCTAssertGreaterThan(m.now, 0)
    }

    func testManualEntryOnAPastDayAndOverlapWarning() async throws {
        let k = try makeKit()
        let day = SummaryService.dayRange(containing: t(2026, 12, 15, 9), timeZone: tz)
        let m = ManualEntryController(userId: k.p.user.id, editor: k.editor, categories: k.r.categories, clock: k.r.clock, day: day)
        XCTAssertEqual(m.draft.startAt, t(2026, 12, 15, 17))
        XCTAssertEqual(m.draft.endAt, t(2026, 12, 15, 18))
        let other = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 15, 17, 30), end: t(2026, 12, 15, 19))
        XCTAssertFalse(m.save())
        XCTAssertEqual(m.overlapWarning.map(\.id), [other.id])
        m.cancelOverlapWarning()
        XCTAssertTrue(m.overlapWarning.isEmpty)
        XCTAssertTrue(m.save(confirmOverlap: true))
    }

    func testManualEntryValidation() async throws {
        let k = try makeKit()
        let m = ManualEntryController(userId: k.p.user.id, editor: k.editor, categories: k.r.categories, clock: k.r.clock)
        m.draft.endAt = k.r.clock.now() + 60
        XCTAssertFalse(m.save())
        XCTAssertEqual(m.errorMessage, SessionEditError.endInFuture.errorDescription)
        m.draft.endAt = m.draft.startAt - 1
        XCTAssertFalse(m.save())
        XCTAssertEqual(m.errorMessage, SessionEditError.endBeforeStart.errorDescription)
        m.draft.endAt = nil
        XCTAssertFalse(m.save())
        XCTAssertEqual(m.errorMessage, SessionEditError.missingEnd.errorDescription)
        m.draft.startAt = k.r.clock.now() + 10
        XCTAssertFalse(m.save())
        XCTAssertEqual(m.errorMessage, SessionEditError.startInFuture.errorDescription)
    }

    func testManualEntryChoicesMustBeActive() async throws {
        let k = try makeKit()
        let now = k.r.clock.now()
        let rick = try seedProfile(k.r, name: "Rick")
        func entry(_ category: UUID, subject: UUID? = nil, activity: UUID? = nil, note: String? = nil) -> SessionEdit {
            SessionEdit(categoryId: category, subjectId: subject, activityId: activity, startAt: now - 600, endAt: now, note: note)
        }
        XCTAssertThrowsError(try k.editor.addManual(userId: k.p.user.id, entry(rick.study.id))) {
            XCTAssertEqual($0 as? TimerError, .categoryUnavailable)
        }
        let lecture = try k.p.activity("Lecture", in: k.r)
        XCTAssertThrowsError(try k.editor.addManual(userId: k.p.user.id, entry(k.p.study.id, subject: lecture.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidSubject)
        }
        let run = try k.p.activity("Run", in: k.r)
        XCTAssertThrowsError(try k.editor.addManual(userId: k.p.user.id, entry(k.p.study.id, activity: run.id))) {
            XCTAssertEqual($0 as? TimerError, .invalidActivity)
        }
        XCTAssertThrowsError(try k.editor.addManual(userId: k.p.user.id, entry(k.p.study.id, note: String(repeating: "x", count: 2_001)))) {
            XCTAssertEqual($0 as? TimerError, .noteTooLong(max: 2_000))
        }
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: k.p.workout.id)
        XCTAssertThrowsError(try k.editor.addManual(userId: k.p.user.id, entry(k.p.workout.id))) {
            XCTAssertEqual($0 as? TimerError, .categoryUnavailable)
        }
        let ok = try k.editor.addManual(userId: k.p.user.id, entry(k.p.study.id, activity: lecture.id, note: "  "))
        XCTAssertNil(ok.note)
        XCTAssertEqual(ok.checkInsAnswered, 0)
    }

    // MARK: History day strip

    func testDayStripFollowsTheWeekAndNeverGoesPastToday() async throws {
        let k = try makeKit()
        _ = try k.r.users.updateSettings(id: k.p.user.id, UserSettings(timeZoneIdentifier: "Asia/Tokyo", weekStartsOn: 1))
        let h = HistoryController(userId: k.p.user.id, summaries: k.summaries, editor: k.editor, timer: k.timer,
                                  users: k.r.users, clock: k.r.clock)
        h.openDay(containing: k.r.clock.now())
        XCTAssertEqual(h.stripDays.count, 7)
        XCTAssertEqual(h.stripDays.first, t(2026, 12, 13), "Sunday start, like the design")
        XCTAssertEqual(h.selectedDayStart, t(2026, 12, 17))
        XCTAssertTrue(h.isFuture(t(2026, 12, 18)))
        XCTAssertFalse(h.isFuture(t(2026, 12, 17)))
        XCTAssertTrue(h.isCurrentWeek)
        h.shiftWeek(by: -1)
        XCTAssertFalse(h.isCurrentWeek)
        XCTAssertEqual(h.selectedDayStart, t(2026, 12, 10))
        XCTAssertEqual(h.stripDays.first, t(2026, 12, 6))
        h.shiftWeek(by: 1)
        h.shiftWeek(by: 1)
        XCTAssertEqual(h.selectedDayStart, t(2026, 12, 17), "a week ahead would be in the future: stops at today")
    }

    // MARK: Summaries for the charts

    func testSessionCountsAndBestDay() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 14, 9), end: t(2026, 12, 14, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 15, 9), end: t(2026, 12, 15, 11))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 12, 15, 23, 30), end: t(2026, 12, 16, 0, 30))
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 12, 17), timeZone: tz, weekStartsOn: 1)
        XCTAssertEqual(week.categories.map(\.sessionCount), [2, 1])
        XCTAssertEqual(week.bestDay?.start, t(2026, 12, 15))
        XCTAssertEqual(week.bestDay?.total, 9_000)
        XCTAssertEqual(week.days[3].categories.first?.sessionCount, 1, "the midnight session also counts on Wednesday")
        let empty = try k.summaries.week(for: k.p.user.id, containing: t(2026, 11, 1), timeZone: tz, weekStartsOn: 1)
        XCTAssertNil(empty.bestDay)
    }

    func testBestDayTieGoesToTheEarlierDay() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 16, 9), end: t(2026, 12, 16, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 14, 9), end: t(2026, 12, 14, 10))
        let week = try k.summaries.week(for: k.p.user.id, containing: t(2026, 12, 17), timeZone: tz, weekStartsOn: 1)
        XCTAssertEqual(week.bestDay?.start, t(2026, 12, 14))
    }

    func testMonthHasEveryDayAndAddsUp() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 11, 30, 23), end: t(2026, 12, 1, 1))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 31, 23), end: t(2027, 1, 1, 0, 30))
        let month = try k.summaries.month(for: k.p.user.id, containing: t(2026, 12, 17), timeZone: tz)
        XCTAssertEqual(month.days.count, 31)
        XCTAssertEqual(month.start, t(2026, 12, 1))
        XCTAssertEqual(month.end, t(2027, 1, 1))
        XCTAssertEqual(month.total, 7_200, "only the December hour of each session crossing the month boundary")
        XCTAssertEqual(SummaryService.monthRange(containing: t(2027, 2, 10), timeZone: tz).end - t(2027, 2, 1), 28 * 86_400)
    }

    func testChartsControllerPeriodsAndNavigation() async throws {
        let k = try makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 12, 17, 9), end: t(2026, 12, 17, 12))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 11, 20, 9), end: t(2026, 11, 20, 10))
        let c = ChartsController(userId: k.p.user.id, summaries: k.summaries, users: k.r.users, clock: k.r.clock)
        c.load()
        XCTAssertEqual(c.period, .week)
        XCTAssertEqual(c.summary?.days.count, 7)
        XCTAssertEqual(c.summary?.start, t(2026, 12, 14), "Monday by default")
        XCTAssertEqual(c.summary?.total, 10_800)
        XCTAssertTrue(c.isCurrent)
        c.showNext()
        XCTAssertEqual(c.summary?.start, t(2026, 12, 14), "never past now")
        c.setPeriod(.day)
        XCTAssertEqual(c.summary?.days.count, 1)
        XCTAssertEqual(c.summary?.total, 10_800)
        c.showPrevious()
        XCTAssertEqual(c.summary?.start, t(2026, 12, 16))
        c.showNext()
        XCTAssertEqual(c.summary?.start, t(2026, 12, 17))
        c.setPeriod(.month)
        c.setPeriod(.month)
        XCTAssertEqual(c.summary?.days.count, 31)
        c.showPrevious()
        XCTAssertEqual(c.summary?.start, t(2026, 11, 1))
        XCTAssertEqual(c.summary?.total, 3_600)
        XCTAssertFalse(c.isCurrent)
        c.showCurrent()
        XCTAssertEqual(c.summary?.start, t(2026, 12, 1))
        XCTAssertEqual(ChartsController.Period.allCases.map(\.title), ["Day", "Week", "Month"])
        XCTAssertEqual(c.timeZone.identifier, "Asia/Tokyo")
    }

    func testChartsErrorAndEnvironment() async throws {
        let k = try makeKit()
        let c = ChartsController(userId: k.p.user.id, summaries: k.summaries, users: k.r.users, clock: k.r.clock)
        try await k.r.db.writer.write { try $0.execute(sql: "ALTER TABLE sessions RENAME TO gone") }
        XCTAssertFalse(c.load())
        XCTAssertNotNil(c.errorMessage)
        let env = try AppEnvironment.inMemory(clock: FixedClock(t(2026, 12, 17, 20)))
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        XCTAssertNotNil(env.chartsController(for: user).summary)
        XCTAssertEqual(env.manualEntryController(for: user).categoryChoices.count, 2)
    }
}
