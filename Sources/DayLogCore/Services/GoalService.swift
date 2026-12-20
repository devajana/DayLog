import Foundation
import GRDB

public enum GoalError: Error, Equatable, LocalizedError {
    case notFound
    case categoryUnavailable
    case subcategoryUnavailable
    case bothSubcategories
    case invalidTarget(max: Int)
    case endDateRequired
    case endDateInPast

    public var errorDescription: String? {
        switch self {
        case .notFound: return "That goal no longer exists."
        case .categoryUnavailable: return "Pick an activity for this goal."
        case .subcategoryUnavailable: return "That sub-category is no longer available."
        case .bothSubcategories: return "Pick one sub-category, or Any."
        case .invalidTarget(let max): return "Pick a target between 1 and \(max)."
        case .endDateRequired: return "Pick when this one-off goal ends."
        case .endDateInPast: return "Pick an end date after today."
        }
    }
}

/// What the New goal screen saves.
public struct GoalDraft: Equatable, Sendable {
    public var categoryId: UUID
    public var activityId: UUID?
    public var subjectId: UUID?
    public var metric: GoalMetric
    /// Minutes for time goals, a count for session goals.
    public var target: Int
    public var period: GoalPeriod
    public var repeats: Bool
    /// One-off goals: the end (exclusive). Ignored when `repeats`.
    public var endAt: Int64?

    public static let maxSessions = 100

    public init(
        categoryId: UUID, activityId: UUID? = nil, subjectId: UUID? = nil, metric: GoalMetric = .minutes,
        target: Int = 600, period: GoalPeriod = .weekly, repeats: Bool = true, endAt: Int64? = nil
    ) {
        self.categoryId = categoryId
        self.activityId = activityId
        self.subjectId = subjectId
        self.metric = metric
        self.target = target
        self.period = period
        self.repeats = repeats
        self.endAt = endAt
    }

    public init(_ goal: Goal) {
        self.init(
            categoryId: goal.categoryId, activityId: goal.activityId, subjectId: goal.subjectId, metric: goal.metric,
            target: goal.target, period: goal.period, repeats: goal.repeats, endAt: goal.endAt
        )
    }

    /// The largest target allowed for this metric and period.
    public var maxTarget: Int {
        metric == .minutes ? period.maxMinutes : Self.maxSessions
    }
}

/// One goal period: [start, end).
public struct GoalWindow: Equatable, Sendable {
    public let start: Int64
    public let end: Int64
}

/// How far a goal is in one period. `value` and `target` are seconds for time goals and counts for session goals.
public struct GoalProgress: Equatable {
    public let goal: Goal
    public let window: GoalWindow
    public let value: Int64
    public let target: Int64

    public var isMet: Bool { value >= target }
    public var remaining: Int64 { max(target - value, 0) }
    /// 0...1 for the ring.
    public var fraction: Double { target > 0 ? min(Double(value) / Double(target), 1) : 0 }
}

/// One goal with its display name and current progress, and what a session adds to it (0 when nothing was added).
public struct GoalImpact: Equatable, Identifiable {
    public let goal: Goal
    public let name: String
    public let color: String
    public let progress: GoalProgress
    /// Seconds (time goals) or sessions (session goals) the session added in the current period.
    public let added: Int64
    public var id: UUID { goal.seriesId }

    /// "Study, 10 h a week"
    public var title: String { GoalText.title(goal, name: name) }
}

/// Goals: create, version, pause, archive, delete, and measure them against sessions.
///
/// Rules:
/// - Time goals add up the seconds of matching sessions inside the period (sessions crossing the edge are split,
///   like every summary); a running session counts up to now.
/// - Session goals count matching sessions that *start* in the period and last at least `minSessionSeconds`
///   (a running one counts once it gets there).
/// - Periods use the profile's time zone and week start. A new goal starts at the beginning of the current
///   period, so time already logged this week counts.
/// - Changing what is measured makes a new version; past periods keep the version that was in effect.
public final class GoalService {
    private let database: AppDatabase
    private let clock: AppClock
    private let fallbackTimeZone: TimeZone

    public init(database: AppDatabase, clock: AppClock = SystemClock(), fallbackTimeZone: TimeZone = .current) {
        self.database = database
        self.clock = clock
        self.fallbackTimeZone = fallbackTimeZone
    }

    // MARK: Periods

    /// The period of `period` that contains `instant`, in the profile's calendar.
    public static func periodRange(
        _ period: GoalPeriod, containing instant: Int64, timeZone: TimeZone, weekStartsOn: Int
    ) -> GoalWindow {
        let range: (start: Int64, end: Int64)
        switch period {
        case .daily: range = SummaryService.dayRange(containing: instant, timeZone: timeZone)
        case .weekly: range = SummaryService.weekRange(containing: instant, timeZone: timeZone, weekStartsOn: weekStartsOn)
        case .monthly: range = SummaryService.monthRange(containing: instant, timeZone: timeZone)
        }
        return GoalWindow(start: range.start, end: range.end)
    }

    /// The goal's period containing `instant`, cut at a one-off goal's end; nil before the goal starts or after it ends.
    public static func window(
        for goal: Goal, containing instant: Int64, timeZone: TimeZone, weekStartsOn: Int
    ) -> GoalWindow? {
        guard instant >= goal.startAt, instant < (goal.endAt ?? .max) else { return nil }
        let range = periodRange(goal.period, containing: instant, timeZone: timeZone, weekStartsOn: weekStartsOn)
        return GoalWindow(start: max(range.start, goal.startAt), end: min(range.end, goal.endAt ?? .max))
    }

    /// The profile's time zone and week start.
    public func calendar(for userId: UUID) throws -> (timeZone: TimeZone, weekStartsOn: Int) {
        try database.writer.read { db in try self.calendar(db, userId: userId) }
    }

    private func calendar(_ db: Database, userId: UUID) throws -> (timeZone: TimeZone, weekStartsOn: Int) {
        let settings = try User.filter(Column("id") == userId.uuidString).fetchOne(db)?.preferences ?? UserSettings()
        return (settings.timeZone(fallback: fallbackTimeZone), settings.effectiveWeekStart)
    }

    // MARK: Writing

    /// Saves a new goal. It starts at the beginning of the current period.
    @discardableResult
    public func create(userId: UUID, _ draft: GoalDraft) throws -> Goal {
        let now = clock.now()
        return try database.writer.write { db in
            let cal = try self.calendar(db, userId: userId)
            try Self.validate(db, userId: userId, draft, now: now)
            let start = Self.periodRange(draft.period, containing: now, timeZone: cal.timeZone, weekStartsOn: cal.weekStartsOn).start
            let goal = Goal(
                userId: userId, categoryId: draft.categoryId, activityId: draft.activityId, subjectId: draft.subjectId,
                metric: draft.metric, target: draft.target, period: draft.period, repeats: draft.repeats,
                startAt: start, endAt: draft.repeats ? nil : draft.endAt, effectiveFrom: start, createdAt: now
            )
            try goal.insert(db)
            return goal
        }
    }

    /// Edits a goal. A change to what is measured closes the current version and starts a new one from now
    /// (past periods keep their old target); a change of only the repeat setting or end date edits it in place.
    @discardableResult
    public func update(userId: UUID, seriesId: UUID, _ draft: GoalDraft) throws -> Goal {
        let now = clock.now()
        return try database.writer.write { db in
            guard var current = try Self.current(db, userId: userId, seriesId: seriesId) else { throw GoalError.notFound }
            try Self.validate(db, userId: userId, draft, now: now, allowPastEnd: !draft.repeats && draft.endAt == current.endAt)
            let measureChanged = current.categoryId != draft.categoryId || current.activityId != draft.activityId
                || current.subjectId != draft.subjectId || current.metric != draft.metric
                || current.target != draft.target || current.period != draft.period
            let endAt = draft.repeats ? nil : draft.endAt
            if !measureChanged {
                guard current.repeats != draft.repeats || current.endAt != endAt else { return current }
                current.repeats = draft.repeats
                current.endAt = endAt
                current.updatedAt = now
                try current.update(db)
                return current
            }
            let cal = try self.calendar(db, userId: userId)
            let periodStart = Self.periodRange(draft.period, containing: now, timeZone: cal.timeZone, weekStartsOn: cal.weekStartsOn).start
            current.effectiveTo = max(now, current.effectiveFrom)
            current.updatedAt = now
            try current.update(db)
            let next = Goal(
                seriesId: current.seriesId, userId: userId, categoryId: draft.categoryId, activityId: draft.activityId,
                subjectId: draft.subjectId, metric: draft.metric, target: draft.target, period: draft.period,
                repeats: draft.repeats, startAt: min(current.startAt, periodStart), endAt: endAt,
                effectiveFrom: current.effectiveTo, status: current.status,
                minSessionSeconds: current.minSessionSeconds, createdAt: now
            )
            try next.insert(db)
            return next
        }
    }

    /// Pause, resume (`.active`) or archive. Doesn't make a new version.
    @discardableResult
    public func setStatus(userId: UUID, seriesId: UUID, _ status: GoalStatus) throws -> Goal {
        let now = clock.now()
        return try database.writer.write { db in
            guard var goal = try Self.current(db, userId: userId, seriesId: seriesId) else { throw GoalError.notFound }
            guard goal.status != status else { return goal }
            goal.status = status
            goal.updatedAt = now
            try goal.update(db)
            return goal
        }
    }

    /// Soft-deletes every version of the goal.
    public func delete(userId: UUID, seriesId: UUID) throws {
        let now = clock.now()
        try database.writer.write { db in
            guard try Self.current(db, userId: userId, seriesId: seriesId) != nil else { throw GoalError.notFound }
            try db.execute(
                sql: "UPDATE goals SET deleted_at = ?, updated_at = ? WHERE user_id = ? AND series_id = ? AND deleted_at IS NULL",
                arguments: [now, now, userId.uuidString, seriesId.uuidString]
            )
        }
    }

    // MARK: Reading

    /// The current version of every goal of the profile, oldest first.
    public func goals(for userId: UUID) throws -> [Goal] {
        try database.writer.read { db in
            try Goal.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("effective_to") == nil)
                .order(Column("created_at"), Column.rowID)
                .fetchAll(db)
        }
    }

    /// Every version of one goal, oldest first.
    public func versions(userId: UUID, seriesId: UUID) throws -> [Goal] {
        try database.writer.read { db in try Self.versions(db, userId: userId, seriesId: seriesId) }
    }

    /// Progress in the period containing `instant` (default now). An ended one-off goal shows its last period.
    public func progress(_ goal: Goal, at instant: Int64? = nil) throws -> GoalProgress {
        let now = clock.now()
        return try database.writer.read { db in
            let cal = try self.calendar(db, userId: goal.userId)
            return try Self.progress(db, goal, at: instant ?? now, now: now, calendar: cal)
        }
    }

    /// The last `count` finished periods before the current one, oldest first (fewer if the goal is newer).
    /// Each period is judged by the version that was in effect at its end.
    public func history(_ goal: Goal, count: Int = 4) throws -> [GoalProgress] {
        let now = clock.now()
        return try database.writer.read { db in
            let cal = try self.calendar(db, userId: goal.userId)
            let versions = try Self.versions(db, userId: goal.userId, seriesId: goal.seriesId)
            let current = Self.periodRange(
                goal.period, containing: Self.anchor(goal, now: now), timeZone: cal.timeZone, weekStartsOn: cal.weekStartsOn
            )
            var results: [GoalProgress] = []
            var cursor = current.start
            while results.count < count, cursor - 1 >= goal.startAt {
                let instant = cursor - 1
                let version = versions.last { $0.effectiveFrom <= instant } ?? versions.first ?? goal
                guard instant >= version.startAt else { break }
                let item = try Self.progress(db, version, at: instant, now: now, calendar: cal)
                guard item.window.start < cursor else { break }
                results.append(item)
                cursor = item.window.start
            }
            return results.reversed()
        }
    }

    /// Active, unfinished goals that a session with these choices would count toward, with their progress now.
    public func counting(userId: UUID, categoryId: UUID, subjectId: UUID?, activityId: UUID?) throws -> [GoalImpact] {
        try impacts(userId: userId, categoryId: categoryId, subjectId: subjectId, activityId: activityId, session: nil)
    }

    /// What a session added to each active goal it counts toward, in the goal's current period.
    public func impact(of session: Session) throws -> [GoalImpact] {
        try impacts(
            userId: session.userId, categoryId: session.categoryId, subjectId: session.subjectId,
            activityId: session.activityId, session: session
        )
    }

    /// Display name: the sub-category if the goal has one, else the category.
    public func name(of goal: Goal) throws -> (name: String, color: String) {
        try database.writer.read { db in try Self.name(db, goal) }
    }

    // MARK: Helpers

    private func impacts(
        userId: UUID, categoryId: UUID, subjectId: UUID?, activityId: UUID?, session: Session?
    ) throws -> [GoalImpact] {
        let now = clock.now()
        return try database.writer.read { db in
            let cal = try self.calendar(db, userId: userId)
            let goals = try Goal.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("effective_to") == nil)
                .filter(Column("status") == GoalStatus.active.rawValue)
                .order(Column("created_at"), Column.rowID)
                .fetchAll(db)
                .filter { !$0.hasEnded(at: now) && $0.counts(categoryId: categoryId, subjectId: subjectId, activityId: activityId) }
            return try goals.map { goal in
                let progress = try Self.progress(db, goal, at: now, now: now, calendar: cal)
                let added = session.map { Self.contribution(of: $0, to: goal, in: progress.window, now: now) } ?? 0
                let name = try Self.name(db, goal)
                return GoalImpact(goal: goal, name: name.name, color: name.color, progress: progress, added: added)
            }
        }
    }

    /// The instant whose period is "current" for a goal: now, or the last moment of an ended one-off goal.
    static func anchor(_ goal: Goal, now: Int64) -> Int64 {
        guard let end = goal.endAt, now >= end else { return max(now, goal.startAt) }
        return end - 1
    }

    static func progress(
        _ db: Database, _ goal: Goal, at instant: Int64, now: Int64, calendar cal: (timeZone: TimeZone, weekStartsOn: Int)
    ) throws -> GoalProgress {
        let anchor = anchor(goal, now: instant)
        let window = window(for: goal, containing: anchor, timeZone: cal.timeZone, weekStartsOn: cal.weekStartsOn)
            ?? GoalWindow(start: goal.startAt, end: goal.startAt)
        var sql = """
            SELECT * FROM sessions
            WHERE user_id = ? AND deleted_at IS NULL AND category_id = ?
              AND start_at < ? AND COALESCE(end_at, ?) > ?
            """
        var arguments: StatementArguments = [goal.userId.uuidString, goal.categoryId.uuidString, window.end, max(now, window.start), window.start]
        if let activity = goal.activityId {
            sql += " AND activity_id = ?"
            arguments += [activity.uuidString]
        }
        if let subject = goal.subjectId {
            sql += " AND subject_id = ?"
            arguments += [subject.uuidString]
        }
        let sessions = try Session.fetchAll(db, sql: sql, arguments: arguments)
        let value = sessions.reduce(Int64(0)) { $0 + contribution(of: $1, to: goal, in: window, now: now) }
        return GoalProgress(goal: goal, window: window, value: value, target: goal.targetValue)
    }

    /// Seconds of the session inside the window (time goals), or 1 if it counts as a session there.
    static func contribution(of session: Session, to goal: Goal, in window: GoalWindow, now: Int64) -> Int64 {
        guard session.deletedAt == nil,
              goal.counts(categoryId: session.categoryId, subjectId: session.subjectId, activityId: session.activityId)
        else { return 0 }
        switch goal.metric {
        case .minutes:
            let end = max(session.endAt ?? now, session.startAt)
            return max(0, min(end, window.end) - max(session.startAt, window.start))
        case .sessions:
            let inWindow = session.startAt >= window.start && session.startAt < window.end
            return inWindow && session.duration(now: now) >= goal.minSessionSeconds ? 1 : 0
        }
    }

    static func current(_ db: Database, userId: UUID, seriesId: UUID) throws -> Goal? {
        try Goal.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("series_id") == seriesId.uuidString)
            .filter(Column("effective_to") == nil)
            .fetchOne(db)
    }

    static func versions(_ db: Database, userId: UUID, seriesId: UUID) throws -> [Goal] {
        try Goal.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("series_id") == seriesId.uuidString)
            .order(Column("effective_from"), Column("created_at"))
            .fetchAll(db)
            .filter { goal in goal.effectiveTo.map { $0 > goal.effectiveFrom } ?? true }
    }

    static func name(_ db: Database, _ goal: Goal) throws -> (name: String, color: String) {
        let category = try Category.filter(Column("id") == goal.categoryId.uuidString).fetchOne(db)
        let subId = goal.subjectId ?? goal.activityId
        let sub = try subId.flatMap { try Subcategory.filter(Column("id") == $0.uuidString).fetchOne(db) }
        return (sub?.name ?? category?.name ?? "Unknown", category?.color ?? "#808080")
    }

    static func validate(_ db: Database, userId: UUID, _ draft: GoalDraft, now: Int64, allowPastEnd: Bool = false) throws {
        let category = try Category.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("id") == draft.categoryId.uuidString)
            .filter(Column("archived_at") == nil)
            .fetchOne(db)
        guard category != nil else { throw GoalError.categoryUnavailable }
        guard draft.activityId == nil || draft.subjectId == nil else { throw GoalError.bothSubcategories }
        let pairs: [(UUID?, SubcategoryKind)] = [(draft.activityId, .activity), (draft.subjectId, .subject)]
        for case let (id?, kind) in pairs {
            let sub = try Subcategory.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == id.uuidString)
                .filter(Column("category_id") == draft.categoryId.uuidString)
                .filter(Column("kind") == kind.rawValue)
                .filter(Column("archived_at") == nil)
                .fetchOne(db)
            guard sub != nil else { throw GoalError.subcategoryUnavailable }
        }
        guard (1...draft.maxTarget).contains(draft.target) else { throw GoalError.invalidTarget(max: draft.maxTarget) }
        if !draft.repeats {
            guard let end = draft.endAt else { throw GoalError.endDateRequired }
            guard allowPastEnd || end > now else { throw GoalError.endDateInPast }
        }
    }
}
