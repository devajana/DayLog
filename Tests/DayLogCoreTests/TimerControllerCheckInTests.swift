import XCTest
import GRDB
@testable import DayLogCore

/// Milestone 5 behavior of the timer screens: reconcile on launch/foreground, banner, permission explanation, sync.
@MainActor
final class TimerControllerCheckInTests: XCTestCase {
    private let S: Int64 = 10_000
    private let I: Int64 = 1_800

    private struct Kit {
        let r: Repos
        let timer: TimerService
        let fake: FakeNotifications
        let scheduler: CheckInScheduler
        let kv: InMemoryKeyValueStore
        let p: SeededProfile

        @MainActor func controller() -> TimerController {
            let c = TimerController(
                userId: p.user.id, timer: timer, categories: r.categories, clock: r.clock,
                checkIns: scheduler, store: kv
            )
            c.load()
            return c
        }
    }

    private func makeKit(permission: NotificationPermission = .granted) async throws -> Kit {
        let r = try makeRepos(now: S)
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let fake = FakeNotifications()
        fake.current = permission
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.refreshPermission()
        return Kit(r: r, timer: timer, fake: fake, scheduler: scheduler, kv: InMemoryKeyValueStore(), p: p)
    }

    func testStartAndStopKeepNotificationsInStep() async throws {
        let k = try await makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        await c.syncTask?.value
        let s = try XCTUnwrap(c.running?.session)
        XCTAssertEqual(k.fake.allIds, [CheckInRequest.identifier(sessionId: s.id, number: 1)])
        c.stop()
        await c.syncTask?.value
        XCTAssertEqual(k.fake.allIds, [])
    }

    func testConfirmedSwitchMovesTheCheckInToTheNewSession() async throws {
        let k = try await makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        c.start(StartRequest(categoryId: k.p.workout.id))
        await c.syncTask?.value
        c.confirmSwitch()
        await c.syncTask?.value
        let new = try XCTUnwrap(c.running?.session)
        XCTAssertEqual(k.fake.allIds, [CheckInRequest.identifier(sessionId: new.id, number: 1)])
    }

    func testOpeningTheAppDuringTheWindowAnswersAndReschedules() async throws {
        let k = try await makeKit()
        let first = k.controller()
        first.start(StartRequest(categoryId: k.p.study.id))
        await first.syncTask?.value
        k.r.clock.set(S + I + 300)
        k.fake.deliverDue(now: k.r.clock.now())
        let c = k.controller()  // app opened (launch or foreground)
        await c.syncTask?.value
        XCTAssertEqual(c.running?.session.checkInsAnswered, 1)
        let s = try XCTUnwrap(c.running?.session)
        XCTAssertEqual(k.fake.allIds, [CheckInRequest.identifier(sessionId: s.id, number: 2)])
        XCTAssertNil(c.autoEnded)
    }

    func testOpeningTheAppAfterAnIgnoredCheckInShowsTheBannerOnce() async throws {
        let k = try await makeKit()
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 5 * I)
        let c = k.controller()
        XCTAssertNil(c.running)
        let banner = try XCTUnwrap(c.autoEnded)
        XCTAssertEqual(banner.session.endAt, S + I)
        XCTAssertEqual(banner.session.endReason, .unansweredCheckIn)
        XCTAssertEqual(banner.title, "Study")
        c.load()
        XCTAssertNotNil(c.autoEnded, "still shown until dismissed")
        c.dismissAutoEndBanner()
        XCTAssertNil(c.autoEnded)
        XCTAssertNil(k.controller().autoEnded, "not shown again after a relaunch")
    }

    func testBannerAppearsForAnAutoEndDetectedInTheBackground() async throws {
        let k = try await makeKit()
        let s = try k.timer.start(userId: k.p.user.id, StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 2 * I + 9)
        await k.scheduler.handle(action: CheckInRequest.stillGoingAction, identifier: CheckInRequest.identifier(sessionId: s.id, number: 1))
        XCTAssertEqual(k.controller().autoEnded?.session.id, s.id)
    }

    func testBannerGoesAwayWhenANewerSessionExists() async throws {
        let k = try await makeKit()
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 5 * I)
        let c = k.controller()
        XCTAssertNotNil(c.autoEnded)
        c.start(StartRequest(categoryId: k.p.workout.id))
        XCTAssertNil(c.autoEnded)
    }

    func testEditEndTimeFromTheBanner() async throws {
        let k = try await makeKit()
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 5 * I)
        let c = k.controller()
        let id = try XCTUnwrap(c.autoEnded?.session.id)
        XCTAssertTrue(c.editEndTime(sessionId: id, endAt: S + 900))
        XCTAssertEqual(c.autoEnded?.session.endAt, S + 900, "banner shows the corrected time")
        XCTAssertFalse(c.editEndTime(sessionId: id, endAt: S - 1))
        XCTAssertEqual(c.errorMessage, TimerError.invalidEndTime.errorDescription)
        XCTAssertTrue(c.editNote(sessionId: id, text: "Forgot to stop"))
        XCTAssertEqual(c.autoEnded?.session.note, "Forgot to stop")
    }

    func testBannerIsPerProfile() async throws {
        let k = try await makeKit()
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 5 * I)
        k.controller().dismissAutoEndBanner()
        XCTAssertNotEqual(TimerController.autoEndSeenKey(for: k.p.user.id), TimerController.autoEndSeenKey(for: UUID()))
    }

    func testColdLaunchReadsThePermissionBeforeApplyingTheRules() async throws {
        // Permission not read yet (the app just launched): a missed check-in must not be counted as answered.
        let r = try makeRepos(now: S)
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id))
        let fake = FakeNotifications()
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        XCTAssertFalse(scheduler.permissionLoaded)
        r.clock.set(S + 5 * I)
        let c = TimerController(userId: p.user.id, timer: timer, categories: r.categories, clock: r.clock, checkIns: scheduler)
        c.load()
        XCTAssertNotNil(c.running, "nothing decided before the permission is known")
        XCTAssertEqual(c.running?.session.checkInsAnswered, 0)
        await c.syncTask?.value   // reads the permission, then loads again
        await c.syncTask?.value   // the follow-up sync
        XCTAssertTrue(scheduler.permissionLoaded)
        XCTAssertNil(c.running)
        XCTAssertEqual(c.autoEnded?.session.endAt, S + I)
    }

    func testSyncReadsThePermissionIfNobodyDidYet() async throws {
        let r = try makeRepos(now: S)
        let p = try seedProfile(r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let s = try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id))
        let fake = FakeNotifications()
        let scheduler = CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.sync()
        XCTAssertTrue(scheduler.permissionLoaded)
        XCTAssertEqual(fake.allIds, [CheckInRequest.identifier(sessionId: s.id, number: 1)])
    }

    // MARK: Permission explanation

    func testFirstStartWithUndecidedPermissionAsksForIt() async throws {
        let k = try await makeKit(permission: .notDetermined)
        let c = k.controller()
        XCTAssertFalse(c.needsPermissionExplanation)
        c.start(StartRequest(categoryId: k.p.study.id))
        XCTAssertTrue(c.needsPermissionExplanation)
        await c.requestNotificationPermission()
        XCTAssertFalse(c.needsPermissionExplanation)
        XCTAssertEqual(k.fake.prompts, 1)
        XCTAssertEqual(k.scheduler.permission, .granted)
        let s = try XCTUnwrap(c.running?.session)
        XCTAssertEqual(k.fake.allIds, [CheckInRequest.identifier(sessionId: s.id, number: 1)], "first check-in scheduled right away")
    }

    func testNotNowAsksAgainNextTime() async throws {
        let k = try await makeKit(permission: .notDetermined)
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        c.declineNotificationPermission()
        XCTAssertFalse(c.needsPermissionExplanation)
        XCTAssertEqual(k.fake.prompts, 0)
        c.stop()
        c.skipNote()
        XCTAssertFalse(c.needsPermissionExplanation, "stopping doesn't ask")
        c.start(StartRequest(categoryId: k.p.study.id))
        XCTAssertTrue(c.needsPermissionExplanation)
    }

    func testNoExplanationOnceDecided() async throws {
        for permission in [NotificationPermission.granted, .denied] {
            let k = try await makeKit(permission: permission)
            let c = k.controller()
            c.start(StartRequest(categoryId: k.p.study.id))
            XCTAssertFalse(c.needsPermissionExplanation, "\(permission)")
        }
    }

    func testDeniedPermissionKeepsTheTimerRunningOnLaunch() async throws {
        let k = try await makeKit(permission: .denied)
        k.controller().start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + 9 * I)
        let c = k.controller()
        XCTAssertNotNil(c.running)
        XCTAssertNil(c.autoEnded)
        XCTAssertEqual(c.elapsed, 9 * I)
    }

    func testWithoutASchedulerTheControllerStillWorks() async throws {
        let k = try await makeKit()
        let c = TimerController(userId: k.p.user.id, timer: k.timer, categories: k.r.categories, clock: k.r.clock)
        c.load()
        c.start(StartRequest(categoryId: k.p.study.id))
        XCTAssertNil(c.syncTask)
        XCTAssertFalse(c.needsPermissionExplanation)
        await c.requestNotificationPermission()
        XCTAssertNotNil(c.running)
    }

    func testRefreshDoesNotCountAsOpeningTheApp() async throws {
        let k = try await makeKit()
        let c = k.controller()
        c.start(StartRequest(categoryId: k.p.study.id))
        k.r.clock.set(S + I + 60)
        c.refresh()
        XCTAssertEqual(c.running?.session.checkInsAnswered, 0)
        c.load()
        XCTAssertEqual(c.running?.session.checkInsAnswered, 1)
    }

    // MARK: Environment

    func testEnvironmentWiresTheSchedulerAndTheDebugInterval() async throws {
        let fake = FakeNotifications()
        let kv = InMemoryKeyValueStore()
        let clock = FixedClock(S)
        let env = try AppEnvironment.inMemory(clock: clock, keyValueStore: kv, notifications: fake)
        await env.checkIns.refreshPermission()
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        XCTAssertFalse(env.shortCheckIns)
        env.shortCheckIns = true
        let c = env.timerController(for: user)
        let study = try XCTUnwrap(try env.categories.categories(for: user.id).first)
        c.start(StartRequest(categoryId: study.id))
        await c.syncTask?.value
        XCTAssertEqual(c.running?.session.checkInInterval, 60)
        XCTAssertEqual(fake.pending.values.first?.fireAt, S + 60)
        // The setting survives a relaunch, and can be turned off again.
        let relaunched = try AppEnvironment.inMemory(clock: clock, keyValueStore: kv)
        XCTAssertTrue(relaunched.shortCheckIns)
        XCTAssertEqual(relaunched.timer.checkInIntervalOverride, 60)
        relaunched.shortCheckIns = false
        XCTAssertNil(relaunched.timer.checkInIntervalOverride)
        XCTAssertEqual(relaunched.timer.checkInInterval, 1_800)
        XCTAssertNil(kv.string(forKey: AppEnvironment.shortCheckInsKey))
    }
}
