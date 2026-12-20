import Foundation
import GRDB

/// Time spent on one subject or activity (or on none: `id == nil`, "No subject" / "No activity").
public struct BreakdownItem: Equatable, Identifiable, Sendable {
    public let id: UUID?
    public let name: String
    public let seconds: Int64
}

/// One category's time in a period, with its subject and activity breakdown.
public struct CategoryTotal: Equatable, Identifiable {
    public let categoryId: UUID
    public let name: String
    public let color: String
    public let icon: String?
    public let sortOrder: Int
    public let seconds: Int64
    /// Sessions of this category that overlap the period (one crossing midnight counts on both days).
    public let sessionCount: Int
    /// Empty when no session in this category had a subject.
    public let subjects: [BreakdownItem]
    /// Empty when no session in this category had an activity.
    public let activities: [BreakdownItem]

    public var id: UUID { categoryId }
}

/// One local day: `[start, end)` in epoch seconds (23 or 25 hours long on daylight-saving days).
public struct DaySummary: Equatable {
    public let start: Int64
    public let end: Int64
    public let total: Int64
    /// Categories with time this day, in the profile's category order.
    public let categories: [CategoryTotal]
    /// Sessions that overlap the day (or start in it), newest first.
    public let sessions: [SessionDetails]
}

/// A run of days (a week or a month), for History and Charts.
public typealias PeriodSummary = WeekSummary

/// A week (or month) of days, for the History week view and the charts.
public struct WeekSummary: Equatable {
    public let start: Int64
    public let end: Int64
    public let days: [DaySummary]
    public let total: Int64
    /// Totals per category across the week, in category order.
    public let categories: [CategoryTotal]

    /// The day with the most time logged (the earliest on a tie); nil if nothing was logged.
    public var bestDay: DaySummary? {
        days.filter { $0.total > 0 }.max { $0.total < $1.total || ($0.total == $1.total && $0.start > $1.start) }
    }
}

/// Totals for days and weeks. Sessions are clamped to the period, so a session that crosses midnight is split
/// between the two days without being stored twice. A running session counts up to now.
///
/// Call `TimerService.reconcile` first (the controllers do), so an abandoned timer is never counted past its first
/// unanswered check-in.
public final class SummaryService {
    private let database: AppDatabase
    private let clock: AppClock

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    // MARK: Calendar helpers

    public static func calendar(_ timeZone: TimeZone, weekStartsOn: Int = UserSettings.defaultWeekStart) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = weekStartsOn
        return calendar
    }

    /// The local day containing `instant`, as `[start, end)`.
    public static func dayRange(containing instant: Int64, timeZone: TimeZone) -> (start: Int64, end: Int64) {
        let calendar = calendar(timeZone)
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(instant)))
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return (Int64(start.timeIntervalSince1970), Int64(end.timeIntervalSince1970))
    }

    /// The start of the day `offset` days after the day containing `instant` (negative = earlier).
    public static func dayStart(offset: Int, from instant: Int64, timeZone: TimeZone) -> Int64 {
        let calendar = calendar(timeZone)
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(instant)))
        return Int64(calendar.date(byAdding: .day, value: offset, to: start)!.timeIntervalSince1970)
    }

    /// The week containing `instant`, starting on `weekStartsOn` (1 = Sunday ... 7 = Saturday).
    public static func weekRange(containing instant: Int64, timeZone: TimeZone, weekStartsOn: Int) -> (start: Int64, end: Int64) {
        let calendar = calendar(timeZone, weekStartsOn: weekStartsOn)
        let interval = calendar.dateInterval(of: .weekOfYear, for: Date(timeIntervalSince1970: TimeInterval(instant)))!
        return (Int64(interval.start.timeIntervalSince1970), Int64(interval.end.timeIntervalSince1970))
    }

    // MARK: Summaries

    /// The day containing `instant` in `timeZone`.
    public func day(for userId: UUID, containing instant: Int64, timeZone: TimeZone) throws -> DaySummary {
        let range = Self.dayRange(containing: instant, timeZone: timeZone)
        return try database.writer.read { db in
            try self.summary(db, userId: userId, start: range.start, end: range.end, now: clock.now())
        }
    }

    /// The week containing `instant`: seven (local) days plus week totals.
    public func week(for userId: UUID, containing instant: Int64, timeZone: TimeZone, weekStartsOn: Int) throws -> WeekSummary {
        try period(for: userId, range: Self.weekRange(containing: instant, timeZone: timeZone, weekStartsOn: weekStartsOn), timeZone: timeZone)
    }

    /// The calendar month containing `instant`: every (local) day plus month totals.
    public func month(for userId: UUID, containing instant: Int64, timeZone: TimeZone) throws -> PeriodSummary {
        try period(for: userId, range: Self.monthRange(containing: instant, timeZone: timeZone), timeZone: timeZone)
    }

    /// The local calendar month containing `instant`, as `[start, end)`.
    public static func monthRange(containing instant: Int64, timeZone: TimeZone) -> (start: Int64, end: Int64) {
        let calendar = calendar(timeZone)
        let interval = calendar.dateInterval(of: .month, for: Date(timeIntervalSince1970: TimeInterval(instant)))!
        return (Int64(interval.start.timeIntervalSince1970), Int64(interval.end.timeIntervalSince1970))
    }

    private func period(for userId: UUID, range: (start: Int64, end: Int64), timeZone: TimeZone) throws -> PeriodSummary {
        let now = clock.now()
        return try database.writer.read { db in
            var days: [DaySummary] = []
            var start = range.start
            while start < range.end {
                let next = Self.dayStart(offset: 1, from: start, timeZone: timeZone)
                days.append(try self.summary(db, userId: userId, start: start, end: next, now: now))
                start = next
            }
            let whole = try self.summary(db, userId: userId, start: range.start, end: range.end, now: now)
            return WeekSummary(start: range.start, end: range.end, days: days, total: whole.total, categories: whole.categories)
        }
    }

    // MARK: Core

    func summary(_ db: Database, userId: UUID, start: Int64, end: Int64, now: Int64) throws -> DaySummary {
        let sessions = try Session.fetchAll(db, sql: """
            SELECT * FROM sessions
            WHERE user_id = ? AND deleted_at IS NULL
              AND start_at < ? AND (COALESCE(end_at, ?) > ? OR start_at >= ?)
            ORDER BY start_at DESC, created_at DESC
            """, arguments: [userId.uuidString, end, max(now, start), start, start])

        func seconds(_ s: Session) -> Int64 {
            let sessionEnd = max(s.endAt ?? now, s.startAt)
            return max(0, min(sessionEnd, end) - max(s.startAt, start))
        }

        let names = try Names(db, userId: userId, sessions: sessions)
        let categoryById = names.categories
        let subName = names.subcategories
        let categoryIds = Set(sessions.map(\.categoryId))

        var totals: [CategoryTotal] = []
        for categoryId in categoryIds {
            let mine = sessions.filter { $0.categoryId == categoryId }
            let total = mine.reduce(0) { $0 + seconds($1) }
            let category = categoryById[categoryId]
            totals.append(CategoryTotal(
                categoryId: categoryId,
                name: category?.name ?? "Unknown",
                color: category?.color ?? "#808080",
                icon: category?.icon,
                sortOrder: category?.sortOrder ?? Int.max,
                seconds: total,
                sessionCount: mine.count,
                subjects: Self.breakdown(mine, key: \.subjectId, names: subName, none: "No subject", seconds: seconds),
                activities: Self.breakdown(mine, key: \.activityId, names: subName, none: "No activity", seconds: seconds)
            ))
        }
        totals.sort { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }

        let details = sessions.map(names.details)
        return DaySummary(
            start: start, end: end,
            total: totals.reduce(0) { $0 + $1.seconds },
            categories: totals,
            sessions: details
        )
    }

    private static func breakdown(
        _ sessions: [Session], key: KeyPath<Session, UUID?>, names: [UUID: String], none: String,
        seconds: (Session) -> Int64
    ) -> [BreakdownItem] {
        guard sessions.contains(where: { $0[keyPath: key] != nil }) else { return [] }
        var buckets: [UUID?: Int64] = [:]
        for s in sessions { buckets[s[keyPath: key], default: 0] += seconds(s) }
        return buckets
            .map { id, secs in BreakdownItem(id: id, name: id.flatMap { names[$0] } ?? none, seconds: secs) }
            .sorted { ($1.seconds, $0.name) < ($0.seconds, $1.name) }
    }

    /// Display names for a batch of sessions of one profile (archived and deleted categories included).
    struct Names {
        let categories: [UUID: Category]
        let subcategories: [UUID: String]

        init(_ db: Database, userId: UUID, sessions: [Session]) throws {
            let categoryIds = Set(sessions.map(\.categoryId))
            let subIds = Set(sessions.flatMap { [$0.subjectId, $0.activityId].compactMap { $0 } })
            let categories = try Category
                .filter(Column("user_id") == userId.uuidString)
                .filter(categoryIds.map(\.uuidString).contains(Column("id")))
                .fetchAll(db)
            let subs = try Subcategory
                .filter(Column("user_id") == userId.uuidString)
                .filter(subIds.map(\.uuidString).contains(Column("id")))
                .fetchAll(db)
            self.categories = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
            self.subcategories = Dictionary(uniqueKeysWithValues: subs.map { ($0.id, $0.name) })
        }

        func details(_ session: Session) -> SessionDetails {
            let category = categories[session.categoryId]
            return SessionDetails(
                session: session,
                categoryName: category?.name ?? "Unknown",
                color: category?.color ?? "#808080",
                icon: category?.icon,
                subjectName: session.subjectId.flatMap { subcategories[$0] },
                activityName: session.activityId.flatMap { subcategories[$0] }
            )
        }
    }
}
