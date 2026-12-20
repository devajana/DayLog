import XCTest
import GRDB
@testable import DayLogCore

/// M7: the History screen and Session Detail, as the views drive them.
@MainActor
final class HistoryControllerTests: XCTestCase {
    private let utc = TimeZone(identifier: "Asia/Tokyo")!

    /// Wall-clock time in Tokyo (no daylight saving, so the arithmetic stays simple).
    private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    private struct Kit {
        let r: Repos
        let p: SeededProfile
        let timer: TimerService
        let editor: SessionEditor
        let fake: FakeNotifications
        let scheduler: CheckInScheduler
        let fallback: TimeZone

        @MainActor func history() -> HistoryController {
            let c = HistoryController(
                userId: p.user.id, summaries: SummaryService(database: r.db, clock: r.clock), editor: editor,
                timer: timer, users: r.users, clock: r.clock, checkIns: scheduler, fallbackTimeZone: fallback
            )
            c.load()
            return c
        }

        @MainActor func detail(_ id: UUID) throws -> SessionDetailController {
            SessionDetailController(userId: p.user.id, details: try editor.session(userId: p.user.id, id: id),
                                    editor: editor, categories: r.categories, clock: r.clock)
        }
    }

    /// "Now" is Wednesday 2026-06-10 20:00 in Tokyo.
    private func makeKit() async throws -> Kit {
        let r = try makeRepos(now: t(2026, 6, 10, 20))
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let fake = FakeNotifications()
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.refreshPermission()
        return Kit(r: r, p: p, timer: timer, editor: SessionEditor(database: r.db, clock: r.clock),
                   fake: fake, scheduler: scheduler, fallback: utc)
    }

    // MARK: Browsing

    func testOpensOnTheCurrentWeekStartingMonday() async throws {
        let k = try await makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 8, 9), end: t(2026, 6, 8, 10))
        try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 6, 10, 7), end: t(2026, 6, 10, 7, 30))
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 7, 9), end: t(2026, 6, 7, 10))
        let h = k.history()
        XCTAssertEqual(h.mode, .week)
        XCTAssertTrue(h.isCurrent)
        XCTAssertEqual(h.week?.start, t(2026, 6, 8))
        XCTAssertEqual(h.week?.days.count, 7)
        XCTAssertEqual(h.week?.total, 5_400, "Sunday the 7th belongs to last week")
        XCTAssertEqual(h.week?.days.map(\.total), [3_600, 0, 1_800, 0, 0, 0, 0] as [Int64])
    }

    func testWeekNavigationNeverGoesPastThisWeek() async throws {
        let k = try await makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 2, 9), end: t(2026, 6, 2, 11))
        let h = k.history()
        h.showNext()
        XCTAssertEqual(h.week?.start, t(2026, 6, 8), "can't go into the future")
        h.showPrevious()
        XCTAssertFalse(h.isCurrent)
        XCTAssertEqual(h.week?.start, t(2026, 6, 1))
        XCTAssertEqual(h.week?.total, 7_200)
        h.showPrevious()
        XCTAssertEqual(h.week?.start, t(2026, 5, 25))
        h.showNext()
        h.showNext()
        XCTAssertTrue(h.isCurrent)
        h.showPrevious()
        h.showCurrent()
        XCTAssertEqual(h.week?.start, t(2026, 6, 8))
    }

    func testDayModeAndOpeningADayFromTheWeek() async throws {
        let k = try await makeKit()
        try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 10))
        let h = k.history()
        h.openDay(containing: t(2026, 6, 9))
        XCTAssertEqual(h.mode, .day)
        XCTAssertEqual(h.day?.start, t(2026, 6, 9))
        XCTAssertEqual(h.day?.total, 3_600)
        XCTAssertFalse(h.isCurrent)
        h.showNext()
        XCTAssertEqual(h.day?.start, t(2026, 6, 10))
        XCTAssertTrue(h.isCurrent)
        h.showNext()
        XCTAssertEqual(h.day?.start, t(2026, 6, 10), "never past today")
        h.showPrevious()
        h.showPrevious()
        XCTAssertEqual(h.day?.start, t(2026, 6, 8))
        h.setMode(.week)
        XCTAssertEqual(h.week?.start, t(2026, 6, 8))
        h.setMode(.week)
        XCTAssertEqual(h.mode, .week)
        h.openDay(containing: t(2026, 7, 1))
        XCTAssertEqual(h.day?.start, t(2026, 6, 10), "a future day opens today instead")
        XCTAssertEqual(HistoryController.Mode.allCases.map(\.title), ["Week", "Day"])
    }

    func testUsesTheProfilesWeekStartAndTimeZone() async throws {
        let k = try await makeKit()
        try k.r.users.updateSettings(id: k.p.user.id, UserSettings(timeZoneIdentifier: "America/New_York", weekStartsOn: 1))
        let h = k.history()
        XCTAssertEqual(h.weekStartsOn, 1)
        XCTAssertEqual(h.timeZone.identifier, "America/New_York")
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let sunday = Int64(ny.date(from: DateComponents(year: 2026, month: 6, day: 7))!.timeIntervalSince1970)
        XCTAssertEqual(h.week?.start, sunday, "in New York it's still Wednesday morning; the week began on Sunday the 7th")
    }

    func testAbandonedTimerIsReconciledBeforeReading() async throws {
        let k = try await makeKit()
        k.r.clock.set(t(2026, 6, 10, 9))
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(t(2026, 6, 10, 20))
        let h = k.history()
        XCTAssertEqual(h.week?.total, 1_800, "ended at the first unanswered check-in")
    }

    // MARK: Search

    func testSearchFollowsTheTextAndClears() async throws {
        let k = try await makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 1, 9), end: t(2026, 6, 1, 10))
        try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "Integration by parts")
        let h = k.history()
        XCTAssertFalse(h.isSearching)
        h.updateSearch("integ")
        XCTAssertTrue(h.isSearching)
        XCTAssertEqual(h.searchResults.map(\.id), [s.id], "search covers all weeks, not just the one shown")
        h.updateSearch("  ")
        XCTAssertFalse(h.isSearching)
        XCTAssertEqual(h.searchResults.count, 0)
    }

    // MARK: Delete and undo

    func testDeleteAndUndo() async throws {
        let k = try await makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "chapter 2")
        let h = k.history()
        h.updateSearch("chapter")
        XCTAssertTrue(h.delete(s.id))
        XCTAssertEqual(h.recentlyDeleted?.id, s.id)
        XCTAssertEqual(h.week?.total, 0)
        XCTAssertEqual(h.searchResults.count, 0, "search refreshes too")
        XCTAssertTrue(h.undoDelete())
        XCTAssertNil(h.recentlyDeleted)
        XCTAssertEqual(h.week?.total, 3_600)
        XCTAssertEqual(h.searchResults.map(\.id), [s.id])
        XCTAssertFalse(h.undoDelete(), "nothing left to undo")
        XCTAssertTrue(h.delete(s.id))
        h.dismissUndo()
        XCTAssertNil(h.recentlyDeleted)
        XCTAssertFalse(h.delete(s.id), "already deleted")
        XCTAssertEqual(h.errorMessage, TimerError.sessionNotFound.errorDescription)
    }

    func testDeletingTheRunningTimerCancelsItsCheckIn() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.pending.count, 1)
        let h = k.history()
        h.delete(s.id)
        await h.syncTask?.value
        XCTAssertEqual(k.fake.pending.count, 0)
        h.undoDelete()
        await h.syncTask?.value
        XCTAssertEqual(k.fake.pending.count, 1, "undo brings the check-in back")
    }

    func testUndoFailureShowsAMessage() async throws {
        let k = try await makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let h = k.history()
        h.delete(s.id)
        try k.editor.restore(userId: k.p.user.id, sessionId: s.id)  // restored elsewhere already
        XCTAssertFalse(h.undoDelete())
        XCTAssertNotNil(h.errorMessage)
    }

    func testDatabaseFailureShowsAMessage() async throws {
        let k = try await makeKit()
        let h = k.history()
        try await k.r.db.writer.write { try $0.execute(sql: "ALTER TABLE sessions RENAME TO gone") }
        XCTAssertFalse(h.load())
        XCTAssertNotNil(h.errorMessage)
        h.errorMessage = nil
        h.updateSearch("anything")
        XCTAssertNotNil(h.errorMessage)
    }

    // MARK: Session Detail

    func testDetailEditsAndSaves() async throws {
        let k = try await makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let d = try k.detail(s.id)
        XCTAssertFalse(d.isRunning)
        XCTAssertFalse(d.hasChanges)
        d.draft.endAt = t(2026, 6, 10, 10, 30)
        d.draft.note = "longer than I thought"
        XCTAssertTrue(d.hasChanges)
        XCTAssertTrue(d.save())
        XCTAssertFalse(d.hasChanges)
        XCTAssertEqual(d.details.session.endAt, t(2026, 6, 10, 10, 30))
        XCTAssertEqual(d.details.session.note, "longer than I thought")
        XCTAssertNil(d.errorMessage)
    }

    func testDetailWarnsAboutOverlapsAndSavesWhenConfirmed() async throws {
        let k = try await makeKit()
        let other = try insertSession(k.r, user: k.p.user, category: k.p.workout, start: t(2026, 6, 10, 11), end: t(2026, 6, 10, 12))
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let d = try k.detail(s.id)
        d.draft.endAt = t(2026, 6, 10, 11, 30)
        XCTAssertFalse(d.save())
        XCTAssertEqual(d.overlapWarning.map(\.id), [other.id])
        XCTAssertEqual(d.details.session.endAt, t(2026, 6, 10, 10), "not saved yet")
        d.cancelOverlapWarning()
        XCTAssertTrue(d.overlapWarning.isEmpty)
        XCTAssertFalse(d.save())
        XCTAssertTrue(d.save(confirmOverlap: true))
        XCTAssertEqual(d.details.session.endAt, t(2026, 6, 10, 11, 30))
        XCTAssertTrue(d.overlapWarning.isEmpty)
        d.draft.note = "only the note changed"
        XCTAssertTrue(d.save(), "an existing overlap doesn't nag again when only the note changes")
    }

    func testDetailShowsValidationErrorsAndCanDiscard() async throws {
        let k = try await makeKit()
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        let d = try k.detail(s.id)
        d.draft.endAt = t(2026, 6, 10, 8)
        XCTAssertFalse(d.save())
        XCTAssertEqual(d.errorMessage, SessionEditError.endBeforeStart.errorDescription)
        d.discardChanges()
        XCTAssertFalse(d.hasChanges)
        XCTAssertNil(d.errorMessage)
        XCTAssertGreaterThan(d.now, 0)
    }

    func testDetailChoicesKeepArchivedCurrentValuesAndClearOnCategoryChange() async throws {
        let k = try await makeKit()
        let calculus = try k.r.categories.addSubcategory(userId: k.p.user.id, categoryId: k.p.study.id, kind: .subject, name: "Calculus")
        let physics = try k.r.categories.addSubcategory(userId: k.p.user.id, categoryId: k.p.study.id, kind: .subject, name: "Physics")
        let lecture = try k.p.activity("Lecture", in: k.r)
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: calculus, activity: lecture,
                                  start: t(2026, 6, 10, 9), end: t(2026, 6, 10, 10))
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: calculus.id)
        _ = try k.r.categories.archiveSubcategory(userId: k.p.user.id, id: physics.id)
        let music = try k.r.categories.addCategory(userId: k.p.user.id, name: "Music", color: "#FF0000")
        _ = try k.r.categories.archiveCategory(userId: k.p.user.id, id: music.id)
        let d = try k.detail(s.id)
        XCTAssertEqual(d.choices(.subject).map(\.name), ["Calculus"], "its own archived subject stays; other archived ones don't")
        XCTAssertEqual(d.choices(.activity).map(\.name), ["Lecture", "Self-study", "Test"])
        XCTAssertEqual(Set(d.categoryChoices.map(\.name)), ["Study", "Workout"])
        d.selectCategory(k.p.workout.id)
        XCTAssertNil(d.draft.subjectId)
        XCTAssertNil(d.draft.activityId)
        XCTAssertEqual(d.choices(.activity).map(\.name), ["Walk", "Run", "Strength training"])
        d.selectCategory(k.p.workout.id)
        d.selectCategory(k.p.study.id)
        XCTAssertEqual(d.draft.subjectId, calculus.id, "going back restores the original choices")
        XCTAssertEqual(d.draft.activityId, lecture.id)
    }

    func testAutoEndedBadgeAndRunningSession() async throws {
        let k = try await makeKit()
        let ended = Session(userId: k.p.user.id, categoryId: k.p.study.id, startAt: t(2026, 6, 10, 9), endAt: t(2026, 6, 10, 9, 30),
                            endReason: .unansweredCheckIn, createdAt: t(2026, 6, 10, 9))
        try await k.r.db.writer.write { try ended.insert($0) }
        XCTAssertTrue(try k.detail(ended.id).wasAutoEnded)
        let running = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id))
        let d = try k.detail(running.id)
        XCTAssertTrue(d.isRunning)
        XCTAssertFalse(d.wasAutoEnded)
    }

    func testEnvironmentBuildsHistoryAndDetail() async throws {
        let env = try AppEnvironment.inMemory(clock: FixedClock(t(2026, 6, 10, 20)))
        let user = try env.users.create(name: "Prak")
        let h = env.historyController(for: user)
        XCTAssertNotNil(h.week)
        let study = try XCTUnwrap(try env.categories.categories(for: user.id).first)
        let s = try env.timer.start(userId: user.id, StartRequest(categoryId: study.id))
        let d = env.sessionDetailController(for: user, details: try env.editor.session(userId: user.id, id: s.id))
        XCTAssertTrue(d.isRunning)
    }
}
