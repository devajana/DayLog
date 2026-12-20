import Foundation
import GRDB

public enum TimerError: Error, Equatable, LocalizedError {
    /// Another session is already running; the screen asks "Stop X and start Y?".
    case sessionAlreadyRunning(Session)
    /// Stop was tapped but nothing is running (for example a second tap on Stop).
    case notRunning
    /// The category is unknown, deleted, archived, or another profile's.
    case categoryUnavailable
    /// The subject is unknown, deleted, archived, another profile's, not a subject, or from another category.
    case invalidSubject
    /// Same as `invalidSubject`, for the activity.
    case invalidActivity
    case sessionNotFound
    case noteTooLong(max: Int)
    /// An end time before the start, in the future, or on a session that is still running.
    case invalidEndTime

    public var errorDescription: String? {
        switch self {
        case .sessionAlreadyRunning:
            return "A timer is already running."
        case .notRunning:
            return "No timer is running."
        case .categoryUnavailable:
            return "That category isn't available any more."
        case .invalidSubject:
            return "That subject isn't available any more. Pick another one."
        case .invalidActivity:
            return "That activity isn't available any more. Pick another one."
        case .sessionNotFound:
            return "That session no longer exists."
        case .noteTooLong(let max):
            return "Notes can be at most \(max) characters."
        case .invalidEndTime:
            return "The end time must be after the start and not in the future."
        }
    }
}

/// What the user picked on the start sheet.
public struct StartRequest: Equatable {
    public var categoryId: UUID
    public var subjectId: UUID?
    public var activityId: UUID?

    public init(categoryId: UUID, subjectId: UUID? = nil, activityId: UUID? = nil) {
        self.categoryId = categoryId
        self.subjectId = subjectId
        self.activityId = activityId
    }

    /// True if `session` was started with exactly these choices.
    public func matches(_ session: Session) -> Bool {
        session.categoryId == categoryId && session.subjectId == subjectId && session.activityId == activityId
    }
}

/// Names and look of a session's category, subject and activity (archived ones included), for display.
public struct SessionDetails: Equatable, Identifiable {
    public let session: Session
    public var id: UUID { session.id }
    public let categoryName: String
    public let color: String
    public let icon: String?
    public let subjectName: String?
    public let activityName: String?

    /// "Study · Calculus · Lecture"
    public var title: String {
        ([categoryName] + [subjectName, activityName].compactMap { $0 }).joined(separator: " \u{00B7} ")
    }
}

/// Starting, stopping and switching timers, and notes on sessions.
///
/// Rules (plan, section 6):
/// - The running session lives only in the database (`end_at IS NULL`), so it survives the app being killed.
/// - Start never silently replaces a running session: it throws `sessionAlreadyRunning` so the screen can ask first.
/// - `stopAndStart` ends the old session and starts the new one in **one transaction**: if starting fails, the old one keeps running.
/// - Stop records the moment of the tap. A note is saved afterwards as a separate update.
/// - Every id is checked against the profile, and subjects/activities against their kind and category.
/// What happened when a "Still going" answer arrived.
public enum CheckInAnswer: Equatable {
    /// The check-in was answered; the session runs on and the next check-in is due at `nextCheckInAt`.
    case answered(Session)
    /// Stale or duplicate answer (already answered, session stopped, unknown, or not due yet): nothing changed.
    case ignored
    /// The answer came after the response window: the session had already ended at that check-in's due time.
    case autoEnded(Session)
}

public final class TimerService {
    public static let maxNoteLength = 2_000

    private let database: AppDatabase
    private let clock: AppClock

    /// Seconds between check-ins for new sessions of a profile that has no interval setting (30 minutes).
    /// The interval is stored on each session, so changing it never rewrites past sessions.
    public var checkInInterval: Int64 = Session.defaultCheckInInterval
    /// Debug-only override for every profile (the 1-minute testing toggle). Wins over the profile's setting.
    public var checkInIntervalOverride: Int64?

    /// The interval a new session of this profile gets: debug override, else the profile's setting, else the default.
    func intervalForNewSession(_ db: Database, userId: UUID) throws -> Int64 {
        if let checkInIntervalOverride { return checkInIntervalOverride }
        let settings = try User.filter(Column("id") == userId.uuidString).fetchOne(db)?.preferences ?? UserSettings()
        if let minutes = settings.checkInMinutes, UserSettings.allowedCheckInMinutes.contains(minutes) {
            return settings.checkInInterval
        }
        return checkInInterval
    }

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    // MARK: Reading

    /// The profile's running session, if any. Call on launch to recover a timer.
    public func runningSession(for userId: UUID) throws -> Session? {
        try database.writer.read { db in try Self.running(db, userId: userId) }
    }

    /// The profile's most recent sessions (running one included), newest first.
    public func recentSessions(for userId: UUID, limit: Int = 20) throws -> [Session] {
        try database.writer.read { db in
            try Session.live
                .filter(Column("user_id") == userId.uuidString)
                .order(Column("start_at").desc, Column("created_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Names for showing a session, including archived (or since deleted) category, subject and activity.
    public func details(for session: Session) throws -> SessionDetails {
        try database.writer.read { db in
            let category = try Category
                .filter(Column("id") == session.categoryId.uuidString)
                .filter(Column("user_id") == session.userId.uuidString)
                .fetchOne(db)
            func name(_ id: UUID?) throws -> String? {
                guard let id else { return nil }
                return try Subcategory
                    .filter(Column("id") == id.uuidString)
                    .filter(Column("user_id") == session.userId.uuidString)
                    .fetchOne(db)?.name
            }
            return SessionDetails(
                session: session,
                categoryName: category?.name ?? "Unknown",
                color: category?.color ?? "#808080",
                icon: category?.icon,
                subjectName: try name(session.subjectId),
                activityName: try name(session.activityId)
            )
        }
    }

    /// The subject and activity of the latest session in this category, for pre-selecting the start sheet.
    /// Items that are archived or deleted since are left out (nil).
    public func lastChoices(for userId: UUID, categoryId: UUID) throws -> StartRequest {
        try database.writer.read { db in
            var request = StartRequest(categoryId: categoryId)
            guard let last = try Session.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("category_id") == categoryId.uuidString)
                .order(Column("start_at").desc, Column("created_at").desc)
                .fetchOne(db) else { return request }
            if let id = last.subjectId,
               (try? Self.checkSubcategory(db, userId: userId, categoryId: categoryId, id: id, kind: .subject)) != nil {
                request.subjectId = id
            }
            if let id = last.activityId,
               (try? Self.checkSubcategory(db, userId: userId, categoryId: categoryId, id: id, kind: .activity)) != nil {
                request.activityId = id
            }
            return request
        }
    }

    // MARK: Start, stop, switch

    /// Starts a session now. Throws `sessionAlreadyRunning(current)` if one is running (nothing changes).
    @discardableResult
    public func start(userId: UUID, _ request: StartRequest) throws -> Session {
        let now = clock.now()
        // The check and the insert share one write transaction, and the database's
        // one-running-session index is the backstop, so two quick taps can never create two sessions.
        return try database.writer.write { db in
            try Self.validate(db, userId: userId, request)
            if let current = try Self.running(db, userId: userId) {
                throw TimerError.sessionAlreadyRunning(current)
            }
            return try self.insertSession(db, userId: userId, request, now: now)
        }
    }

    /// Ends the running session now (if any) and starts the new one, atomically.
    /// With nothing running it just starts; `stopped` is then nil.
    @discardableResult
    public func stopAndStart(userId: UUID, _ request: StartRequest) throws -> (stopped: Session?, started: Session) {
        let now = clock.now()
        return try database.writer.write { db in
            try Self.validate(db, userId: userId, request)
            var stopped: Session?
            if var current = try Self.running(db, userId: userId) {
                try Self.end(&current, db, at: now)
                stopped = current
            }
            let started = try self.insertSession(db, userId: userId, request, now: now)
            return (stopped, started)
        }
    }

    /// Ends the running session at the moment of the call. Throws `notRunning` if there is none.
    @discardableResult
    public func stop(userId: UUID) throws -> Session {
        let now = clock.now()
        return try database.writer.write { db in
            guard var current = try Self.running(db, userId: userId) else { throw TimerError.notRunning }
            try Self.end(&current, db, at: now)
            return current
        }
    }

    // MARK: Check-ins

    /// Every profile's running session (check-ins are scheduled for all of them).
    public func allRunningSessions() throws -> [Session] {
        try database.writer.read { db in
            try Session.live.filter(Column("end_at") == nil).order(Column("start_at")).fetchAll(db)
        }
    }

    /// Applies the check-in rules to the profile's running session, as of now. Safe to call any number of times.
    ///
    /// For each check-in that is due (`T = nextCheckInAt <= now`):
    /// - `checkInsEnabled == false` (notifications off or not yet allowed): no check-in was ever shown, so it counts
    ///   as answered. The timer runs until stopped, and allowing notifications later never ends it retroactively.
    /// - `now > T + interval`: unanswered. The session ends at exactly `T` with reason `unanswered_check_in`.
    /// - `T <= now < T + interval` and `userIsOpeningApp`: opening the app counts as answering it.
    /// - otherwise (within the window, app not opened): wait.
    ///
    /// Returns the session if this call auto-ended it.
    @discardableResult
    public func reconcile(userId: UUID, userIsOpeningApp: Bool, checkInsEnabled: Bool) throws -> Session? {
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Self.running(db, userId: userId) else { return nil }
            return try Self.apply(&session, db, now: now, opening: userIsOpeningApp, enabled: checkInsEnabled)
        }
    }

    /// `reconcile` for every profile's running session, without counting app opens as answers (another profile's
    /// check-in is not answered by someone else opening the app). Returns the sessions it auto-ended.
    @discardableResult
    public func reconcileAll(checkInsEnabled: Bool) throws -> [Session] {
        let now = clock.now()
        return try database.writer.write { db in
            var ended: [Session] = []
            for var session in try Session.live.filter(Column("end_at") == nil).fetchAll(db) {
                if let done = try Self.apply(&session, db, now: now, opening: false, enabled: checkInsEnabled) {
                    ended.append(done)
                }
            }
            return ended
        }
    }

    /// "Still going" on check-in number `checkIn` of a session (from a notification, so no profile is needed).
    /// Answers count until the end of the response window (`T + interval`, inclusive). Duplicate, early, or stale
    /// answers change nothing.
    @discardableResult
    public func answerCheckIn(sessionId: UUID, checkIn: Int) throws -> CheckInAnswer {
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Session.live.filter(Column("id") == sessionId.uuidString).fetchOne(db),
                  session.isRunning,
                  checkIn == session.checkInsAnswered + 1 else { return .ignored }
            let due = session.nextCheckInAt
            guard now >= due else { return .ignored }
            guard now <= due + session.checkInInterval else {
                try Self.endUnanswered(&session, db, at: due, now: now)
                return .autoEnded(session)
            }
            session.checkInsAnswered += 1
            session.updatedAt = now
            try session.update(db)
            return .answered(session)
        }
    }

    /// "Stop" on a check-in notification: stops that session now, but only if it is the one still running
    /// (a stale notification never stops a newer timer). Returns the stopped session, or nil.
    @discardableResult
    public func stop(sessionId: UUID) throws -> Session? {
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Session.live.filter(Column("id") == sessionId.uuidString).fetchOne(db),
                  session.isRunning else { return nil }
            try Self.end(&session, db, at: now)
            return session
        }
    }

    /// "Edit end time" (for example after an auto-end): start <= end <= now, ended sessions only.
    /// The end reason is kept, so History can still show that the session was auto-ended.
    @discardableResult
    public func setEndTime(userId: UUID, sessionId: UUID, endAt: Int64) throws -> Session {
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Session.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == sessionId.uuidString)
                .fetchOne(db) else { throw TimerError.sessionNotFound }
            guard !session.isRunning, endAt >= session.startAt, endAt <= now else { throw TimerError.invalidEndTime }
            guard session.endAt != endAt else { return session }
            session.endAt = endAt
            session.updatedAt = now
            try session.update(db)
            return session
        }
    }

    // MARK: Notes

    /// Sets (or clears, with nil or blank text) the note of one of the profile's sessions, running or ended.
    @discardableResult
    public func setNote(userId: UUID, sessionId: UUID, note: String?) throws -> Session {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = (trimmed?.isEmpty ?? true) ? nil : trimmed
        if let clean, clean.count > Self.maxNoteLength { throw TimerError.noteTooLong(max: Self.maxNoteLength) }
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Session.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == sessionId.uuidString)
                .fetchOne(db) else { throw TimerError.sessionNotFound }
            guard session.note != clean else { return session }
            session.note = clean
            session.updatedAt = now
            try session.update(db)
            return session
        }
    }

    // MARK: Helpers

    private static func running(_ db: Database, userId: UUID) throws -> Session? {
        try Session.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("end_at") == nil)
            .fetchOne(db)
    }

    private func insertSession(_ db: Database, userId: UUID, _ request: StartRequest, now: Int64) throws -> Session {
        let session = Session(
            userId: userId, categoryId: request.categoryId,
            subjectId: request.subjectId, activityId: request.activityId,
            startAt: now, checkInInterval: try intervalForNewSession(db, userId: userId), createdAt: now
        )
        try session.insert(db)
        return session
    }

    /// Ends at `now`, but never before the start (the phone's clock may have been moved back).
    private static func end(_ session: inout Session, _ db: Database, at now: Int64) throws {
        session.endAt = max(now, session.startAt)
        session.endReason = .manual
        session.updatedAt = now
        try session.update(db)
    }

    private static func apply(_ session: inout Session, _ db: Database, now: Int64, opening: Bool, enabled: Bool) throws -> Session? {
        var changed = false
        var answeredByOpening = false
        while session.isRunning {
            let due = session.nextCheckInAt
            if due > now { break }
            if !enabled {
                session.checkInsAnswered += 1
                changed = true
            } else if now > due + session.checkInInterval {
                try endUnanswered(&session, db, at: due, now: now)
                return session
            } else if opening && !answeredByOpening && now < due + session.checkInInterval {
                session.checkInsAnswered += 1
                answeredByOpening = true
                changed = true
            } else {
                break
            }
        }
        if changed {
            session.updatedAt = now
            try session.update(db)
        }
        return nil
    }

    private static func endUnanswered(_ session: inout Session, _ db: Database, at due: Int64, now: Int64) throws {
        session.endAt = max(due, session.startAt)
        session.endReason = .unansweredCheckIn
        session.updatedAt = now
        try session.update(db)
    }

    private static func validate(_ db: Database, userId: UUID, _ request: StartRequest) throws {
        let category = try Category.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("id") == request.categoryId.uuidString)
            .filter(Column("archived_at") == nil)
            .fetchOne(db)
        guard category != nil else { throw TimerError.categoryUnavailable }
        if let id = request.subjectId {
            do { try checkSubcategory(db, userId: userId, categoryId: request.categoryId, id: id, kind: .subject) }
            catch { throw TimerError.invalidSubject }
        }
        if let id = request.activityId {
            do { try checkSubcategory(db, userId: userId, categoryId: request.categoryId, id: id, kind: .activity) }
            catch { throw TimerError.invalidActivity }
        }
    }

    /// Throws unless `id` is a live, active sub category of this kind, in this category, of this profile.
    private static func checkSubcategory(
        _ db: Database, userId: UUID, categoryId: UUID, id: UUID, kind: SubcategoryKind
    ) throws {
        let count = try Subcategory.live
            .filter(Column("id") == id.uuidString)
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("category_id") == categoryId.uuidString)
            .filter(Column("kind") == kind.rawValue)
            .filter(Column("archived_at") == nil)
            .fetchCount(db)
        guard count == 1 else { throw TimerError.invalidSubject }
    }
}
