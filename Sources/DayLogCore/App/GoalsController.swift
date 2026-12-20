import Foundation
import Observation

/// One row of the Goals screen (and one ring on Today).
public struct GoalRow: Equatable, Identifiable {
    public let goal: Goal
    public let name: String
    public let color: String
    public let progress: GoalProgress
    /// Oldest first, up to 4 finished periods (the dots).
    public let history: [GoalProgress]
    /// "Study, 10 h a week"
    public let title: String
    /// "7h 2m of 10h · Repeats weekly"
    public let detail: String
    /// "Hit 3 of last 4 weeks" or "One-off goal, 8 weeks left"
    public let footnote: String
    public var id: UUID { goal.seriesId }
}

/// The Goals tab: Active, Paused and Past goals with this period's progress and the last 4 periods.
@MainActor
@Observable
public final class GoalsController {
    public enum Tab: String, CaseIterable, Identifiable {
        case active = "Active"
        case paused = "Paused"
        case past = "Past"
        public var id: String { rawValue }
    }

    public let userId: UUID
    public var tab: Tab = .active
    public private(set) var rows: [GoalRow] = []
    public var errorMessage: String?

    private let goals: GoalService
    private let clock: AppClock

    public init(userId: UUID, goals: GoalService, clock: AppClock) {
        self.userId = userId
        self.goals = goals
        self.clock = clock
    }

    /// Rows on the selected tab.
    public var visibleRows: [GoalRow] { rows(in: tab) }

    /// Active goals (the rings on Today).
    public var activeRows: [GoalRow] { rows(in: .active) }

    public func rows(in tab: Tab) -> [GoalRow] {
        rows.filter { Self.tab(for: $0.goal, now: clock.now()) == tab }
    }

    /// Past = archived or a one-off goal that has ended; otherwise by status.
    public static func tab(for goal: Goal, now: Int64) -> Tab {
        if goal.status == .archived || goal.hasEnded(at: now) { return .past }
        return goal.status == .paused ? .paused : .active
    }

    @discardableResult
    public func load() -> Bool {
        perform {}
    }

    @discardableResult
    public func pause(_ seriesId: UUID) -> Bool {
        perform { _ = try goals.setStatus(userId: userId, seriesId: seriesId, .paused) }
    }

    @discardableResult
    public func resume(_ seriesId: UUID) -> Bool {
        perform { _ = try goals.setStatus(userId: userId, seriesId: seriesId, .active) }
    }

    @discardableResult
    public func archive(_ seriesId: UUID) -> Bool {
        perform { _ = try goals.setStatus(userId: userId, seriesId: seriesId, .archived) }
    }

    @discardableResult
    public func delete(_ seriesId: UUID) -> Bool {
        perform { try goals.delete(userId: userId, seriesId: seriesId) }
    }

    private func reload() throws {
        let now = clock.now()
        let cal = try goals.calendar(for: userId)
        rows = try goals.goals(for: userId).map { goal in
            let name = try goals.name(of: goal)
            let progress = try goals.progress(goal)
            let history = try goals.history(goal)
            return GoalRow(
                goal: goal, name: name.name, color: name.color, progress: progress, history: history,
                title: GoalText.title(goal, name: name.name),
                detail: GoalText.progress(progress) + " \u{00B7} " + GoalText.schedule(goal, timeZone: cal.timeZone),
                footnote: GoalText.footnote(
                    goal, history: history, now: now, timeZone: cal.timeZone, weekStartsOn: cal.weekStartsOn
                )
            )
        }
    }

    private func perform(_ work: () throws -> Void) -> Bool {
        var failure: Error?
        do { try work() } catch { failure = error }
        do { try reload() } catch { failure = failure ?? error }
        if let failure {
            errorMessage = (failure as? LocalizedError)?.errorDescription ?? "Something went wrong. Please try again."
            return false
        }
        errorMessage = nil
        return true
    }
}

/// The New goal (and Edit goal) screen.
@MainActor
@Observable
public final class NewGoalController {
    public let userId: UUID
    /// The goal being edited, nil for a new one.
    public let editing: Goal?
    public private(set) var categories: [Category] = []
    /// Activities then subjects of the selected category ("Any" is nil).
    public private(set) var subcategories: [Subcategory] = []
    public private(set) var draft: GoalDraft?
    public private(set) var saved: Goal?
    public var errorMessage: String?
    public private(set) var timeZone: TimeZone = .current
    public private(set) var weekStartsOn = UserSettings.defaultWeekStart

    private let goals: GoalService
    private let categoryRepository: CategoryRepository
    private let clock: AppClock

    public static let minuteStep = 30
    public static let defaultMinutes: [GoalPeriod: Int] = [.daily: 60, .weekly: 600, .monthly: 2400]
    public static let defaultSessions = 4

    public init(userId: UUID, goals: GoalService, categories: CategoryRepository, clock: AppClock, editing: Goal? = nil) {
        self.userId = userId
        self.goals = goals
        self.categoryRepository = categories
        self.clock = clock
        self.editing = editing
    }

    @discardableResult
    public func load() -> Bool {
        attempt {
            let cal = try goals.calendar(for: userId)
            timeZone = cal.timeZone
            weekStartsOn = cal.weekStartsOn
            categories = try categoryRepository.categories(for: userId)
            if let editing {
                draft = GoalDraft(editing)
            } else if let first = categories.first {
                draft = GoalDraft(categoryId: first.id)
            }
            try loadSubcategories()
        }
    }

    public var selectedSubcategoryId: UUID? { draft?.activityId ?? draft?.subjectId }

    @discardableResult
    public func selectCategory(_ id: UUID) -> Bool {
        guard var current = draft, current.categoryId != id else { return false }
        current.categoryId = id
        current.activityId = nil
        current.subjectId = nil
        draft = current
        return attempt { try loadSubcategories() }
    }

    /// nil = "Any".
    public func selectSubcategory(_ id: UUID?) {
        guard var current = draft else { return }
        let sub = subcategories.first { $0.id == id }
        current.activityId = sub?.kind == .activity ? sub?.id : nil
        current.subjectId = sub?.kind == .subject ? sub?.id : nil
        draft = current
    }

    /// Time spent / Sessions. Switching puts in a sensible default target.
    public func setMetric(_ metric: GoalMetric) {
        guard var current = draft, current.metric != metric else { return }
        current.metric = metric
        current.target = metric == .minutes ? Self.defaultMinutes[current.period] ?? 600 : Self.defaultSessions
        draft = current
    }

    public func setPeriod(_ period: GoalPeriod) {
        guard var current = draft, current.period != period else { return }
        current.period = period
        if current.metric == .minutes { current.target = Self.defaultMinutes[period] ?? 600 }
        current.target = min(current.target, current.maxTarget)
        if !current.repeats { current.endAt = defaultEnd(for: period) }
        draft = current
    }

    /// "Renew every week" switch. Off makes a one-off goal that ends with the current period by default.
    public func setRepeats(_ repeats: Bool) {
        guard var current = draft, current.repeats != repeats else { return }
        current.repeats = repeats
        current.endAt = repeats ? nil : (current.endAt ?? defaultEnd(for: current.period))
        draft = current
    }

    /// One-off goals: the goal runs through the end of the day containing `day`.
    public func setEndDay(_ day: Int64) {
        guard var current = draft else { return }
        current.endAt = SummaryService.dayRange(containing: day, timeZone: timeZone).end
        draft = current
    }

    /// "+": half an hour (time) or one session, up to the period's maximum.
    public func increment() {
        guard var current = draft else { return }
        current.target = min(current.target + step, current.maxTarget)
        draft = current
    }

    /// "-": never below one step.
    public func decrement() {
        guard var current = draft else { return }
        current.target = max(current.target - step, step)
        draft = current
    }

    private var step: Int { draft?.metric == .sessions ? 1 : Self.minuteStep }

    /// The number in the stepper: "10", "1.5", "4".
    public var targetNumber: String {
        guard let draft else { return "" }
        guard draft.metric == .minutes else { return "\(draft.target)" }
        return GoalText.hours(draft.target)
    }

    /// The unit beside it: "hours", "hour" or "sessions".
    public var targetUnit: String {
        guard let draft else { return "" }
        if draft.metric == .sessions { return draft.target == 1 ? "session" : "sessions" }
        return draft.target == 60 ? "hour" : "hours"
    }

    /// "Study 10 hours every week"
    public var summary: String {
        guard let draft else { return "" }
        let category = categories.first { $0.id == draft.categoryId }
        let name = subcategories.first { $0.id == selectedSubcategoryId }?.name ?? category?.name ?? ""
        return GoalText.sentence(name: name, draft, timeZone: timeZone)
    }

    /// "Renew every week"
    public var renewLabel: String { "Renew every \(draft?.period.noun ?? "week")" }

    /// "Weeks run Monday to Sunday." (only shown for weekly goals).
    public var weekNote: String { GoalText.weekNote(weekStartsOn: weekStartsOn) }

    @discardableResult
    public func save() -> Bool {
        guard let draft else {
            errorMessage = GoalError.categoryUnavailable.errorDescription
            return false
        }
        return attempt {
            if let editing {
                saved = try goals.update(userId: userId, seriesId: editing.seriesId, draft)
            } else {
                saved = try goals.create(userId: userId, draft)
            }
        }
    }

    private func defaultEnd(for period: GoalPeriod) -> Int64 {
        GoalService.periodRange(period, containing: clock.now(), timeZone: timeZone, weekStartsOn: weekStartsOn).end
    }

    private func loadSubcategories() throws {
        guard let categoryId = draft?.categoryId else {
            subcategories = []
            return
        }
        let all = try categoryRepository.subcategories(for: userId, categoryId: categoryId)
        subcategories = all.filter { $0.kind == .activity } + all.filter { $0.kind == .subject }
    }

    private func attempt(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Something went wrong. Please try again."
            return false
        }
    }
}
