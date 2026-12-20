import Foundation
import GRDB

public enum EndReason: String, Codable, DatabaseValueConvertible {
    /// The user tapped Stop (or switched to another timer).
    case manual
    /// The session was ended at the first check-in the user did not answer.
    case unansweredCheckIn = "unanswered_check_in"
}

/// One timed block of Study or Workout. `endAt == nil` means it is still running.
public struct Session: Codable, Equatable, Identifiable, FetchableRecord, PersistableRecord, SoftDeletable {
    public var id: UUID
    public var userId: UUID
    public var categoryId: UUID
    public var subjectId: UUID?
    public var activityId: UUID?
    /// UTC epoch seconds.
    public var startAt: Int64
    public var endAt: Int64?
    /// Set if and only if `endAt` is set (enforced by the database).
    public var endReason: EndReason?
    /// Seconds between check-ins; stored per session so changing the setting never rewrites history.
    public var checkInInterval: Int64
    public var checkInsAnswered: Int
    public var note: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public static let defaultCheckInInterval: Int64 = 1800

    public init(
        id: UUID = UUID(),
        userId: UUID,
        categoryId: UUID,
        subjectId: UUID? = nil,
        activityId: UUID? = nil,
        startAt: Int64,
        endAt: Int64? = nil,
        endReason: EndReason? = nil,
        checkInInterval: Int64 = Session.defaultCheckInInterval,
        checkInsAnswered: Int = 0,
        note: String? = nil,
        createdAt: Int64,
        updatedAt: Int64? = nil,
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.userId = userId
        self.categoryId = categoryId
        self.subjectId = subjectId
        self.activityId = activityId
        self.startAt = startAt
        self.endAt = endAt
        self.endReason = endReason
        self.checkInInterval = checkInInterval
        self.checkInsAnswered = checkInsAnswered
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    public static let databaseTableName = "sessions"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }

    enum CodingKeys: String, CodingKey {
        case id, note
        case userId = "user_id"
        case categoryId = "category_id"
        case subjectId = "subject_id"
        case activityId = "activity_id"
        case startAt = "start_at"
        case endAt = "end_at"
        case endReason = "end_reason"
        case checkInInterval = "check_in_interval"
        case checkInsAnswered = "check_ins_answered"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }

    // MARK: Derived values (duration is never stored)

    public var isRunning: Bool { endAt == nil }

    /// Seconds spent so far (running) or in total (ended).
    public func duration(now: Int64) -> Int64 {
        (endAt ?? now) - startAt
    }

    /// Due time of check-in number `n` (1-based): `start + n * interval`.
    public func checkInDueAt(_ n: Int) -> Int64 {
        startAt + Int64(n) * checkInInterval
    }

    /// Due time of the next check-in the user still owes an answer to.
    public var nextCheckInAt: Int64 {
        checkInDueAt(checkInsAnswered + 1)
    }
}
