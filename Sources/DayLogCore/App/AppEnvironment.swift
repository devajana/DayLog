import Foundation

/// The app's composition root: builds the database, repositories and controllers once and hands them
/// to the screens. Tests build the same thing with `inMemory(...)`.
@MainActor
public final class AppEnvironment {
    public let database: AppDatabase
    public let clock: AppClock
    public let users: UserRepository
    public let categories: CategoryRepository
    public let activeUser: ActiveUserController
    public let timer: TimerService
    public let checkIns: CheckInScheduler
    public let summaries: SummaryService
    public let editor: SessionEditor
    public let exporter: CSVExporter
    public let goals: GoalService
    private let keyValueStore: KeyValueStore

    public static let shortCheckInsKey = "daylog.debug.shortCheckIns"
    public static let shortCheckInInterval: Int64 = 60

    public init(
        database: AppDatabase, clock: AppClock, keyValueStore: KeyValueStore,
        notifications: NotificationScheduling? = nil
    ) {
        self.database = database
        self.clock = clock
        self.keyValueStore = keyValueStore
        let users = UserRepository(database: database, clock: clock)
        self.users = users
        self.categories = CategoryRepository(database: database, clock: clock)
        let timer = TimerService(database: database, clock: clock)
        self.timer = timer
        self.summaries = SummaryService(database: database, clock: clock)
        self.editor = SessionEditor(database: database, clock: clock)
        self.exporter = CSVExporter(database: database, clock: clock)
        self.goals = GoalService(database: database, clock: clock)
        self.checkIns = CheckInScheduler(
            timer: timer, users: users, notifications: notifications ?? NoNotifications(), clock: clock
        )
        timer.checkInIntervalOverride = keyValueStore.string(forKey: Self.shortCheckInsKey) == nil
            ? nil : Self.shortCheckInInterval
        self.activeUser = ActiveUserController(
            repository: users,
            store: CurrentUserStore(store: keyValueStore, users: users)
        )
    }

    /// A loaded categories controller for one profile (Home and the category settings share it).
    public func categoriesController(for user: User) -> CategoriesController {
        let controller = CategoriesController(userId: user.id, repository: categories, store: keyValueStore)
        controller.load()
        return controller
    }

    /// A loaded timer controller for one profile; a running timer is recovered from the database.
    public func timerController(for user: User) -> TimerController {
        let controller = TimerController(
            userId: user.id, timer: timer, categories: categories, clock: clock,
            checkIns: checkIns, store: keyValueStore, editor: editor, goals: goals
        )
        controller.load()
        return controller
    }

    /// The Today screen's controller for one profile, showing today.
    public func todayController(for user: User) -> TodayController {
        let controller = TodayController(
            userId: user.id, summaries: summaries, timer: timer, users: users, clock: clock, checkIns: checkIns
        )
        controller.load()
        return controller
    }

    /// A loaded History controller for one profile.
    public func historyController(for user: User) -> HistoryController {
        let controller = HistoryController(
            userId: user.id, summaries: summaries, editor: editor, timer: timer, users: users, clock: clock,
            checkIns: checkIns
        )
        controller.load()
        return controller
    }

    /// Session Detail for one of the profile's sessions.
    public func sessionDetailController(for user: User, details: SessionDetails) -> SessionDetailController {
        SessionDetailController(userId: user.id, details: details, editor: editor, categories: categories, clock: clock)
    }

    /// The Charts tab for one profile.
    public func chartsController(for user: User) -> ChartsController {
        let controller = ChartsController(userId: user.id, summaries: summaries, users: users, clock: clock)
        controller.load()
        return controller
    }

    /// "+ Add a manual entry", starting on `day` (History's selected day) or today.
    public func manualEntryController(for user: User, day: (start: Int64, end: Int64)? = nil) -> ManualEntryController {
        ManualEntryController(userId: user.id, editor: editor, categories: categories, clock: clock, day: day)
    }

    /// The Goals tab (and the rings on Today) for one profile.
    public func goalsController(for user: User) -> GoalsController {
        let controller = GoalsController(userId: user.id, goals: goals, clock: clock)
        controller.load()
        return controller
    }

    /// New goal, or Edit goal when `editing` is given.
    public func newGoalController(for user: User, editing: Goal? = nil) -> NewGoalController {
        let controller = NewGoalController(
            userId: user.id, goals: goals, categories: categories, clock: clock, editing: editing
        )
        controller.load()
        return controller
    }

    /// Settings > Preferences for one profile.
    public func preferencesController(for user: User) -> PreferencesController {
        let controller = PreferencesController(userId: user.id, users: users, exporter: exporter)
        controller.load()
        return controller
    }

    /// Testing aid (shown only in debug builds): check-ins every minute for new timers of every profile,
    /// whatever their own interval setting.
    public var shortCheckIns: Bool {
        get { keyValueStore.string(forKey: Self.shortCheckInsKey) != nil }
        set {
            keyValueStore.setString(newValue ? "1" : nil, forKey: Self.shortCheckInsKey)
            timer.checkInIntervalOverride = newValue ? Self.shortCheckInInterval : nil
        }
    }

    /// The real app: SQLite file in Application Support, the system clock, `UserDefaults`.
    /// `notifications` is the app's `UNUserNotificationCenter` adapter.
    public static func live(notifications: NotificationScheduling) throws -> AppEnvironment {
        let database = try AppDatabase.onDisk(at: AppDatabase.defaultURL())
        return AppEnvironment(
            database: database, clock: SystemClock(), keyValueStore: UserDefaultsStore(), notifications: notifications
        )
    }

    /// Throwaway in-memory environment for tests and SwiftUI previews.
    public static func inMemory(
        clock: AppClock = SystemClock(),
        keyValueStore: KeyValueStore = InMemoryKeyValueStore(),
        notifications: NotificationScheduling? = nil
    ) throws -> AppEnvironment {
        AppEnvironment(
            database: try AppDatabase.inMemory(), clock: clock, keyValueStore: keyValueStore,
            notifications: notifications
        )
    }
}
