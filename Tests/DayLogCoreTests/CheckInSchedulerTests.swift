import XCTest
import GRDB
@testable import DayLogCore

/// A stand-in for `UNUserNotificationCenter` that records everything.
@MainActor
final class FakeNotifications: NotificationScheduling {
    var current: NotificationPermission = .granted
    var answerToPrompt: NotificationPermission = .granted
    var prompts = 0
    var pending: [String: CheckInRequest] = [:]
    var delivered: [String: CheckInRequest] = [:]
    var scheduled: [CheckInRequest] = []
    var removed: [String] = []
    var failNextSchedule = false

    func permission() async -> NotificationPermission { current }
    func requestPermission() async -> NotificationPermission {
        prompts += 1
        if current == .notDetermined { current = answerToPrompt }
        return current
    }
    func pendingIdentifiers() async -> [String] { Array(pending.keys) }
    func deliveredIdentifiers() async -> [String] { Array(delivered.keys) }
    func schedule(_ request: CheckInRequest) async throws {
        if failNextSchedule {
            failNextSchedule = false
            throw TimerError.sessionNotFound
        }
        scheduled.append(request)
        pending[request.identifier] = request
    }
    func remove(identifiers: [String]) async {
        removed += identifiers
        for id in identifiers {
            pending[id] = nil
            delivered[id] = nil
        }
    }

    /// iOS showing every pending notification whose time has come.
    func deliverDue(now: Int64) {
        for (id, request) in pending where request.fireAt <= now {
            pending[id] = nil
            delivered[id] = request
        }
    }

    /// The system dropping everything (for example a reboot edge case).
    func dropAll() {
        pending = [:]
        delivered = [:]
    }

    var allIds: Set<String> { Set(pending.keys).union(delivered.keys) }
}

@MainActor
final class CheckInSchedulerTests: XCTestCase {
    private let S: Int64 = 10_000
    private let I: Int64 = 1_800

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let fake: FakeNotifications
        let scheduler: CheckInScheduler
        let p: SeededProfile
        let calculus: Subcategory
        let lecture: Subcategory
    }

    private func makeKit(permission: NotificationPermission = .granted) async throws -> Kit {
        let r = try makeRepos(now: S)
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let fake = FakeNotifications()
        fake.current = permission
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.refreshPermission()
        let calculus = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        return Kit(r: r, timer: timer, fake: fake, scheduler: scheduler, p: p, calculus: calculus,
                   lecture: try p.activity("Lecture", in: r))
    }

    private func id(_ s: Session, _ n: Int) -> String { CheckInRequest.identifier(sessionId: s.id, number: n) }

    // MARK: Scheduling

    func testStartingSchedulesExactlyCheckInOne() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id, subjectId: k.calculus.id, activityId: k.lecture.id))
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(s, 1)])
        let request = try XCTUnwrap(k.fake.pending[id(s, 1)])
        XCTAssertEqual(request.fireAt, S + I)
        XCTAssertEqual(request.sessionId, s.id)
        XCTAssertEqual(request.number, 1)
        XCTAssertEqual(request.title, "Still studying?")
        XCTAssertEqual(request.body, "Study \u{00B7} Calculus \u{00B7} Lecture: 30m so far.")
        XCTAssertNil(k.scheduler.lastError)
    }

    func testSyncIsIdempotent() async throws {
        let k = try await makeKit()
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        await k.scheduler.sync()
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.scheduled.count, 1)
        XCTAssertEqual(k.fake.removed, [])
    }

    func testStopCancelsTheCheckIn() async throws {
        let k = try await makeKit()
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        try k.timer.stop(userId: k.p.user.id)
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [])
    }

    func testSwitchingReplacesTheOldSessionsCheckIn() async throws {
        let k = try await makeKit()
        let old = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.r.clock.set(S + 600)
        let new = try k.timer.stopAndStart(userId: k.p.user.id, StartRequest(categoryId: k.p.workout.id)).started
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(new, 1)])
        XCTAssertTrue(k.fake.removed.contains(id(old, 1)))
        XCTAssertEqual(k.fake.pending[id(new, 1)]?.title, "Still working out?")
        XCTAssertEqual(k.fake.pending[id(new, 1)]?.fireAt, S + 600 + I)
    }

    func testStillGoingSchedulesTheNextOneAndClearsTheAnsweredOne() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.r.clock.set(S + I + 30)
        k.fake.deliverDue(now: k.r.clock.now())
        XCTAssertEqual(Set(k.fake.delivered.keys), [id(s, 1)])
        var changes = 0
        k.scheduler.onChange = { changes += 1 }
        await k.scheduler.handle(action: CheckInRequest.stillGoingAction, identifier: id(s, 1))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(k.fake.allIds, [id(s, 2)], "only one check-in pending at a time; the answered one is cleared")
        XCTAssertEqual(k.fake.pending[id(s, 2)]?.fireAt, S + 2 * I)
        XCTAssertEqual(k.fake.pending[id(s, 2)]?.body, "Study: 1h so far.")
    }

    func testTappingTheNotificationItselfCountsAsStillGoing() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + I + 1)
        await k.scheduler.handle(action: "com.apple.UNNotificationDefaultActionIdentifier", identifier: id(s, 1))
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id)?.checkInsAnswered, 1)
    }

    func testStopActionEndsTheSessionAndCancelsEverything() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.r.clock.set(S + I + 77)
        k.fake.deliverDue(now: k.r.clock.now())
        await k.scheduler.handle(action: CheckInRequest.stopAction, identifier: id(s, 1))
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
        let ended = try XCTUnwrap(try k.timer.recentSessions(for: k.p.user.id).first)
        XCTAssertEqual(ended.endAt, S + I + 77)
        XCTAssertEqual(ended.endReason, .manual)
        XCTAssertEqual(k.fake.allIds, [])
    }

    func testForeignIdentifiersAreIgnored() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        var changes = 0
        k.scheduler.onChange = { changes += 1 }
        await k.scheduler.handle(action: CheckInRequest.stopAction, identifier: "something.else")
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(try k.timer.runningSession(for: k.p.user.id), s)
        // Notifications that are not check-ins are never touched by sync.
        k.fake.pending["other.reminder"] = CheckInRequest(identifier: "other.reminder", sessionId: UUID(), number: 1, fireAt: 1, title: "", body: "")
        await k.scheduler.sync()
        XCTAssertNotNil(k.fake.pending["other.reminder"])
    }

    // MARK: Unanswered and recovery

    func testIgnoredCheckInLeadsToNoFollowUpsAndEndsTheSession() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.r.clock.set(S + I + 10)
        k.fake.deliverDue(now: k.r.clock.now())
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(s, 1)], "the delivered one stays; nothing new is scheduled")
        XCTAssertEqual(k.fake.scheduled.count, 1)
        k.r.clock.set(S + 2 * I + 1)
        await k.scheduler.sync()
        XCTAssertNil(try k.timer.runningSession(for: k.p.user.id))
        XCTAssertEqual(k.fake.allIds, [], "the stale check-in is removed from Notification Center")
        XCTAssertEqual(k.fake.scheduled.count, 1, "no notification spam")
    }

    func testAnswerAfterTheWindowReportsTheAutoEnd() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 2 * I + 5)
        await k.scheduler.handle(action: CheckInRequest.stillGoingAction, identifier: id(s, 1))
        let ended = try XCTUnwrap(try k.timer.recentSessions(for: k.p.user.id).first)
        XCTAssertEqual(ended.endReason, .unansweredCheckIn)
        XCTAssertEqual(ended.endAt, S + I)
    }

    func testADroppedFutureCheckInIsRescheduled() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.fake.dropAll()  // e.g. after a reboot the system lost it
        k.r.clock.set(S + 600)
        await k.scheduler.sync()
        XCTAssertEqual(Set(k.fake.pending.keys), [id(s, 1)])
        XCTAssertEqual(k.fake.scheduled.count, 2)
    }

    func testADueCheckInSwipedAwayIsNotReshown() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.r.clock.set(S + I + 5)
        k.fake.deliverDue(now: k.r.clock.now())
        k.fake.delivered = [:]  // user swiped it away
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [])
        XCTAssertEqual(k.fake.scheduled.count, 1)
        XCTAssertTrue(try XCTUnwrap(try k.timer.runningSession(for: k.p.user.id)).isRunning)
        _ = s
    }

    // MARK: Permission

    func testWithoutPermissionNothingIsScheduledAndTimersNeverAutoEnd() async throws {
        for permission in [NotificationPermission.denied, .notDetermined] {
            let k = try await makeKit(permission: permission)
            XCTAssertFalse(k.scheduler.checkInsEnabled)
            try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
            await k.scheduler.sync()
            XCTAssertEqual(k.fake.scheduled, [], "\(permission)")
            k.r.clock.set(S + 10 * I)
            await k.scheduler.sync()
            XCTAssertNotNil(try k.timer.runningSession(for: k.p.user.id), "\(permission): keeps running until stopped")
        }
    }

    func testRevokingPermissionRemovesPendingCheckIns() async throws {
        let k = try await makeKit()
        try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        await k.scheduler.sync()
        k.fake.current = .denied
        await k.scheduler.refreshPermission()
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [])
    }

    func testPermissionIsAskedOnlyWhenNotDetermined() async throws {
        let k = try await makeKit(permission: .notDetermined)
        k.fake.answerToPrompt = .denied
        let first = await k.scheduler.requestPermissionIfNeeded()
        let second = await k.scheduler.requestPermissionIfNeeded()
        XCTAssertEqual(first, .denied)
        XCTAssertEqual(second, .denied)
        XCTAssertEqual(k.fake.prompts, 1)
        XCTAssertEqual(k.scheduler.permission, .denied)
    }

    func testGrantingPermissionLaterSchedulesTheNextFutureCheckIn() async throws {
        let k = try await makeKit(permission: .notDetermined)
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 2 * I + 100)
        await k.scheduler.sync()  // check-ins 1 and 2 were never shown: counted as answered
        await k.scheduler.requestPermissionIfNeeded()
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(s, 3)])
        XCTAssertNotNil(try k.timer.runningSession(for: k.p.user.id))
    }

    func testSchedulingFailureIsReportedAndRetried() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.fake.failNextSchedule = true
        await k.scheduler.sync()
        XCTAssertNotNil(k.scheduler.lastError)
        await k.scheduler.sync()
        XCTAssertNil(k.scheduler.lastError)
        XCTAssertEqual(k.fake.allIds, [id(s, 1)])
    }

    // MARK: Profiles

    func testEachProfilesTimerHasItsOwnCheckInWithTheNameInTheText() async throws {
        let k = try await makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let mine = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.workout.id))
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(mine, 1), id(theirs, 1)])
        XCTAssertEqual(k.fake.pending[id(mine, 1)]?.body, "Prak: Study: 30m so far.")
        XCTAssertEqual(k.fake.pending[id(theirs, 1)]?.body, "Anu: Workout: 30m so far.")
    }

    func testDeletingAProfileRemovesItsCheckIns() async throws {
        let k = try await makeKit()
        let other = try seedProfile(k.r, name: "Anu")
        let theirs = try k.timer.start(userId: other.user.id, StartRequest(categoryId: other.workout.id))
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [id(theirs, 1)])
        try k.r.users.softDelete(id: other.user.id)
        await k.scheduler.sync()
        XCTAssertEqual(k.fake.allIds, [])
    }

    // MARK: Small pieces

    func testIdentifierRoundTripAndRejects() async {
        let u = UUID()
        let ident = CheckInRequest.identifier(sessionId: u, number: 7)
        XCTAssertEqual(ident, "daylog.checkin.\(u.uuidString).7")
        XCTAssertEqual(CheckInRequest.parse(ident)?.sessionId, u)
        XCTAssertEqual(CheckInRequest.parse(ident)?.number, 7)
        XCTAssertTrue(CheckInRequest.isCheckIn(ident))
        for bad in ["", "daylog.checkin", "daylog.checkin.nope.1", "daylog.checkin.\(u.uuidString).0",
                    "daylog.checkin.\(u.uuidString).x", "other.checkin.\(u.uuidString).1", "daylog.checkin.\(u.uuidString).1.2"] {
            XCTAssertNil(CheckInRequest.parse(bad), bad)
        }
    }

    func testTitles() async {
        XCTAssertEqual(CheckInText.title(categoryName: "Study"), "Still studying?")
        XCTAssertEqual(CheckInText.title(categoryName: "WORKOUT"), "Still working out?")
        XCTAssertEqual(CheckInText.title(categoryName: "Music"), "Still on Music?")
    }

    func testNoNotificationsDoesNothing() async throws {
        let none = NoNotifications()
        let permission = await none.permission()
        let asked = await none.requestPermission()
        let pending = await none.pendingIdentifiers()
        let delivered = await none.deliveredIdentifiers()
        XCTAssertEqual(permission, .notDetermined)
        XCTAssertEqual(asked, .notDetermined)
        XCTAssertEqual(pending, [])
        XCTAssertEqual(delivered, [])
        try await none.schedule(CheckInRequest(identifier: "x", sessionId: UUID(), number: 1, fireAt: 1, title: "", body: ""))
        await none.remove(identifiers: ["x"])
    }
}
