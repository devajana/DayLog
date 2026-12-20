import Foundation
import GRDB

/// What a goal counts: time spent (target in minutes) or sessions (target is a count).
public enum GoalMetric: String, Codable, CaseIterable, DatabaseValueConvertible, Sendable {
    case minutes
    case sessions
}

/// How long one goal period is. Days and weeks follow the profile's time zone and week start.
public enum GoalPeriod: String, Codable, CaseIterable, DatabaseValueConvertible, Sendable {
    case daily
    case weekly
    case monthly

    /// "day", "week", "month"
    public var noun: String {
        switch self {
        case .daily: return "day"
        case .weekly: return "week"
        case .monthly: return "month"
        }
    }

    /// "Daily", "Weekly", "Monthly" (the period picker).
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The largest time target that fits in one period, in minutes.
    public var maxMinutes: Int {
        switch self {
        case .daily: return 24 * 60
        case .weekly: return 7 * 24 * 60
        case .monthly: return 31 * 24 * 60
        }
    }
}

public enum GoalStatus: String, Codable, CaseIterable, DatabaseValueConvertible, Sendable {
    case active
    case paused
    case archived
}

/// One version of a goal. Versions of the same goal share `seriesId`; the current one has `effectiveTo == nil`.
public struct Goal: Codable, Equatable, Identifiable, FetchableRecord, PersistableRecord, SoftDeletable {
    public var id: UUID
    public var seriesId: UUID
    public var userId: UUID
    public var categoryId: UUID
    /// At most one of `activityId` / `subjectId` is set ("Sub-category (optional)"); nil = any.
    public var activityId: UUID?
    public var subjectId: UUID?
    public var metric: GoalMetric
    /// Minutes for `.minutes`, a count for `.sessions`.
    public var target: Int
    public var period: GoalPeriod
    /// false = a one-off goal that runs until `endAt`.
    public var repeats: Bool
    /// Start of the first period (UTC epoch seconds).
    public var startAt: Int64
    /// End of a one-off goal (exclusive); nil for repeating goals.
    public var endAt: Int64?
    public var effectiveFrom: Int64
    public var effectiveTo: Int64?
    public var status: GoalStatus
    /// Sessions shorter than this don't count toward a sessions goal.
    public var minSessionSeconds: Int64
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public static let defaultMinSessionSeconds: Int64 = 600

    public init(
        id: UUID = UUID(),
        seriesId: UUID? = nil,
        userId: UUID,
        categoryId: UUID,
        activityId: UUID? = nil,
        subjectId: UUID? = nil,
        metric: GoalMetric,
        target: Int,
        period: GoalPeriod,
        repeats: Bool = true,
        startAt: Int64,
        endAt: Int64? = nil,
        effectiveFrom: Int64? = nil,
        effectiveTo: Int64? = nil,
        status: GoalStatus = .active,
        minSessionSeconds: Int64 = Goal.defaultMinSessionSeconds,
        createdAt: Int64,
        updatedAt: Int64? = nil,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.seriesId = seriesId ?? id
        self.userId = userId
        self.categoryId = categoryId
        self.activityId = activityId
        self.subjectId = subjectId
        self.metric = metric
        self.target = target
        self.period = period
        self.repeats = repeats
        self.startAt = startAt
        self.endAt = endAt
        self.effectiveFrom = effectiveFrom ?? startAt
        self.effectiveTo = effectiveTo
        self.status = status
        self.minSessionSeconds = minSessionSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    /// The target in the unit progress is measured in: seconds for time goals, a count for session goals.
    public var targetValue: Int64 {
        metric == .minutes ? Int64(target) * 60 : Int64(target)
    }

    /// A one-off goal whose end has passed.
    public func hasEnded(at now: Int64) -> Bool {
        endAt.map { now >= $0 } ?? false
    }

    /// Whether a session with these choices counts toward the goal.
    public func counts(categoryId: UUID, subjectId: UUID?, activityId: UUID?) -> Bool {
        guard categoryId == self.categoryId else { return false }
        if let wanted = self.activityId, wanted != activityId { return false }
        if let wanted = self.subjectId, wanted != subjectId { return false }
        return true
    }

    public static let databaseTableName = "goals"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    enum CodingKeys: String, CodingKey {
        case id, metric, target, period, repeats, status
        case seriesId = "series_id"
        case userId = "user_id"
        case categoryId = "category_id"
        case activityId = "activity_id"
        case subjectId = "subject_id"
        case startAt = "start_at"
        case endAt = "end_at"
        case effectiveFrom = "effective_from"
        case effectiveTo = "effective_to"
        case minSessionSeconds = "min_session_seconds"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}
