import Foundation
import Observation

/// The Today screen: one local day at a time (today by default), with totals, breakdowns and the session list.
@MainActor
@Observable
public final class TodayController {
    public let userId: UUID
    public private(set) var summary: DaySummary?
    /// Any instant inside the day being shown.
    public private(set) var day: Int64
    public var errorMessage: String?

    private let summaries: SummaryService
    private let timer: TimerService
    private let users: UserRepository
    private let clock: AppClock
    private let checkIns: CheckInScheduler?
    private let fallbackTimeZone: TimeZone

    public init(
        userId: UUID, summaries: SummaryService, timer: TimerService, users: UserRepository, clock: AppClock,
        checkIns: CheckInScheduler? = nil, fallbackTimeZone: TimeZone = .current
    ) {
        self.userId = userId
        self.summaries = summaries
        self.timer = timer
        self.users = users
        self.clock = clock
        self.checkIns = checkIns
        self.fallbackTimeZone = fallbackTimeZone
        self.day = clock.now()
    }

    /// The profile's time zone (its setting, or the phone's).
    public var timeZone: TimeZone {
        ((try? users.find(id: userId))??.preferences ?? UserSettings()).timeZone(fallback: fallbackTimeZone)
    }

    public var isToday: Bool {
        SummaryService.dayRange(containing: day, timeZone: timeZone).start
            == SummaryService.dayRange(containing: clock.now(), timeZone: timeZone).start
    }

    /// Applies the check-in rules (without counting as opening the app), then reads the day.
    @discardableResult
    public func load() -> Bool {
        do {
            if let checkIns, checkIns.permissionLoaded {
                try timer.reconcile(userId: userId, userIsOpeningApp: false, checkInsEnabled: checkIns.checkInsEnabled)
            }
            summary = try summaries.day(for: userId, containing: day, timeZone: timeZone)
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load this day."
            return false
        }
    }

    public func showPreviousDay() {
        day = SummaryService.dayStart(offset: -1, from: day, timeZone: timeZone)
        load()
    }

    /// Never goes past today.
    public func showNextDay() {
        guard !isToday else { return }
        day = SummaryService.dayStart(offset: 1, from: day, timeZone: timeZone)
        if day > clock.now() { day = clock.now() }
        load()
    }

    public func showToday() {
        day = clock.now()
        load()
    }

    /// Shows the day containing `instant` (used by History).
    public func show(dayContaining instant: Int64) {
        day = min(instant, clock.now())
        load()
    }
}
