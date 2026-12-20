import Foundation
import GRDB

/// Problems with edited times. Category, subject, activity and note problems use `TimerError`.
public enum SessionEditError: Error, Equatable, LocalizedError {
    case startInFuture
    case endBeforeStart
    case endInFuture
    /// A running session keeps running: use Stop to end it.
    case runningSessionCannotHaveEnd
    /// A finished session needs an end time.
    case missingEnd

    public var errorDescription: String? {
        switch self {
        case .startInFuture: return "The start time can't be in the future."
        case .endBeforeStart: return "The end time can't be before the start."
        case .endInFuture: return "The end time can't be in the future."
        case .runningSessionCannotHaveEnd: return "This timer is still running. Stop it to set an end time."
        case .missingEnd: return "A finished session needs an end time."
        }
    }
}

/// The editable fields of a session, as shown on Session Detail.
public struct SessionEdit: Equatable {
    public var categoryId: UUID
    public var subjectId: UUID?
    public var activityId: UUID?
    public var startAt: Int64
    public var endAt: Int64?
    public var note: String?

    public init(categoryId: UUID, subjectId: UUID? = nil, activityId: UUID? = nil, startAt: Int64, endAt: Int64?, note: String? = nil) {
        self.categoryId = categoryId
        self.subjectId = subjectId
        self.activityId = activityId
        self.startAt = startAt
        self.endAt = endAt
        self.note = note
    }

    public init(_ session: Session) {
        self.init(
            categoryId: session.categoryId, subjectId: session.subjectId, activityId: session.activityId,
            startAt: session.startAt, endAt: session.endAt, note: session.note
        )
    }
}

/// Editing, deleting (with undo) and searching past sessions: the History screen's rules.
///
/// - Times: start <= now; finished sessions need start <= end <= now; a running session has no end (Stop ends it).
/// - Category, subject and activity: unchanged values are always allowed (even if archived since); a new value must
///   be live and active, of the right kind, and the subject/activity must belong to the session's category.
/// - Overlaps with other sessions are allowed but reported, so the screen can warn first.
/// - Changing a running session's start counts the check-ins that would already be due as answered (the user is
///   in the app editing it), so the edit never auto-ends the timer.
/// - The end reason is kept, so an auto-ended session stays marked as auto-ended after its end time is corrected.
public final class SessionEditor {
    /// The most search results returned.
    public static let searchLimit = 200

    private let database: AppDatabase
    private let clock: AppClock

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    // MARK: Reading

    public func session(userId: UUID, id: UUID) throws -> SessionDetails {
        try database.writer.read { db in
            let session = try Self.live(db, userId: userId, id: id)
            return try SummaryService.Names(db, userId: userId, sessions: [session]).details(session)
        }
    }

    /// Other live sessions of the profile that overlap `[start, end)` (a running one counts up to now).
    public func overlaps(userId: UUID, start: Int64, end: Int64?, excluding id: UUID? = nil) throws -> [SessionDetails] {
        let now = clock.now()
        let end = end ?? max(now, start)
        return try database.writer.read { db in
            let sessions = try Session.fetchAll(db, sql: """
                SELECT * FROM sessions
                WHERE user_id = ? AND deleted_at IS NULL AND id != ?
                  AND start_at < ? AND COALESCE(end_at, ?) > ?
                ORDER BY start_at
                """, arguments: [userId.uuidString, id?.uuidString ?? "", max(end, start + 1), max(now, start), start])
            let names = try SummaryService.Names(db, userId: userId, sessions: sessions)
            return sessions.map(names.details)
        }
    }

    // MARK: Editing

    /// Saves an edit after checking it. Throws `SessionEditError` or `TimerError`.
    @discardableResult
    public func save(userId: UUID, sessionId: UUID, _ edit: SessionEdit) throws -> Session {
        let now = clock.now()
        let trimmed = edit.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = (trimmed?.isEmpty ?? true) ? nil : trimmed
        if let note, note.count > TimerService.maxNoteLength { throw TimerError.noteTooLong(max: TimerService.maxNoteLength) }
        return try database.writer.write { db in
            var session = try Self.live(db, userId: userId, id: sessionId)
            try Self.checkTimes(session: session, edit, now: now)
            try Self.checkChoices(db, userId: userId, session: session, edit)

            var updated = session
            updated.categoryId = edit.categoryId
            updated.subjectId = edit.subjectId
            updated.activityId = edit.activityId
            updated.startAt = edit.startAt
            updated.endAt = edit.endAt
            updated.note = note
            if session.isRunning && edit.startAt != session.startAt {
                updated.checkInsAnswered = Int(max(0, now - edit.startAt) / max(1, session.checkInInterval))
            }
            guard updated != session else { return session }
            updated.updatedAt = now
            try updated.update(db)
            session = updated
            return session
        }
    }

    // MARK: Manual entry

    /// Adds a finished session after the fact ("+ Add a manual entry"). Needs an end; times follow the edit rules;
    /// the category, subject and activity must be active. Overlaps are allowed (check `overlaps` first to warn).
    @discardableResult
    public func addManual(userId: UUID, _ entry: SessionEdit) throws -> Session {
        let now = clock.now()
        let trimmed = entry.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = (trimmed?.isEmpty ?? true) ? nil : trimmed
        if let note, note.count > TimerService.maxNoteLength { throw TimerError.noteTooLong(max: TimerService.maxNoteLength) }
        return try database.writer.write { db in
            if entry.startAt > now { throw SessionEditError.startInFuture }
            guard let end = entry.endAt else { throw SessionEditError.missingEnd }
            if end < entry.startAt { throw SessionEditError.endBeforeStart }
            if end > now { throw SessionEditError.endInFuture }
            let category = try Category.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == entry.categoryId.uuidString)
                .filter(Column("archived_at") == nil)
                .fetchCount(db) == 1
            guard category else { throw TimerError.categoryUnavailable }
            if let id = entry.subjectId, !(try Self.isActive(db, userId: userId, categoryId: entry.categoryId, id: id, kind: .subject)) {
                throw TimerError.invalidSubject
            }
            if let id = entry.activityId, !(try Self.isActive(db, userId: userId, categoryId: entry.categoryId, id: id, kind: .activity)) {
                throw TimerError.invalidActivity
            }
            let session = Session(
                userId: userId, categoryId: entry.categoryId, subjectId: entry.subjectId, activityId: entry.activityId,
                startAt: entry.startAt, endAt: end, endReason: .manual, note: note, createdAt: now
            )
            try session.insert(db)
            return session
        }
    }

    // MARK: Delete and undo

    /// Soft-deletes a session (a running one stops counting at once). Keep the result for `restore`.
    @discardableResult
    public func delete(userId: UUID, sessionId: UUID) throws -> Session {
        let now = clock.now()
        return try database.writer.write { db in
            var session = try Self.live(db, userId: userId, id: sessionId)
            session.deletedAt = now
            session.updatedAt = now
            try session.update(db)
            return session
        }
    }

    /// Undo for `delete`. A session that was running comes back running, unless another timer was started in the
    /// meantime: then it comes back ended at the moment it was deleted.
    @discardableResult
    public func restore(userId: UUID, sessionId: UUID) throws -> Session {
        let now = clock.now()
        return try database.writer.write { db in
            guard var session = try Session
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == sessionId.uuidString)
                .fetchOne(db), let deletedAt = session.deletedAt else { throw TimerError.sessionNotFound }
            if session.isRunning {
                let otherRunning = try Session.live
                    .filter(Column("user_id") == userId.uuidString)
                    .filter(Column("end_at") == nil)
                    .fetchCount(db) > 0
                if otherRunning {
                    session.endAt = max(deletedAt, session.startAt)
                    session.endReason = .manual
                }
            }
            session.deletedAt = nil
            session.updatedAt = now
            try session.update(db)
            return session
        }
    }

    // MARK: Search

    /// Live sessions of the profile whose note contains every word of `query` (word prefixes, ignoring case and
    /// accents), newest first. Punctuation and search operators in the query are treated as plain text.
    public func search(userId: UUID, query: String, limit: Int = SessionEditor.searchLimit) throws -> [SessionDetails] {
        guard let match = Self.matchExpression(query) else { return [] }
        return try database.writer.read { db in
            let sessions = try Session.fetchAll(db, sql: """
                SELECT s.* FROM sessions s
                JOIN sessions_fts f ON f.rowid = s.rowid
                WHERE sessions_fts MATCH ? AND s.user_id = ? AND s.deleted_at IS NULL
                ORDER BY s.start_at DESC, s.created_at DESC
                LIMIT ?
                """, arguments: [match, userId.uuidString, limit])
            let names = try SummaryService.Names(db, userId: userId, sessions: sessions)
            return sessions.map(names.details)
        }
    }

    /// Rebuilds the notes index from the sessions table (for example after a VACUUM).
    public func rebuildSearchIndex() throws {
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO sessions_fts(sessions_fts) VALUES ('rebuild')")
        }
    }

    /// `calc "lec` -> `"calc"* "lec"*`; nil when there is nothing to search for.
    static func matchExpression(_ query: String) -> String? {
        let words = query
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    // MARK: Helpers

    private static func live(_ db: Database, userId: UUID, id: UUID) throws -> Session {
        guard let session = try Session.live
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("id") == id.uuidString)
            .fetchOne(db) else { throw TimerError.sessionNotFound }
        return session
    }

    private static func checkTimes(session: Session, _ edit: SessionEdit, now: Int64) throws {
        if edit.startAt > now { throw SessionEditError.startInFuture }
        if session.isRunning {
            if edit.endAt != nil { throw SessionEditError.runningSessionCannotHaveEnd }
            return
        }
        guard let end = edit.endAt else { throw SessionEditError.missingEnd }
        if end < edit.startAt { throw SessionEditError.endBeforeStart }
        if end > now { throw SessionEditError.endInFuture }
    }

    private static func checkChoices(_ db: Database, userId: UUID, session: Session, _ edit: SessionEdit) throws {
        if edit.categoryId != session.categoryId {
            let ok = try Category.live
                .filter(Column("user_id") == userId.uuidString)
                .filter(Column("id") == edit.categoryId.uuidString)
                .filter(Column("archived_at") == nil)
                .fetchCount(db) == 1
            guard ok else { throw TimerError.categoryUnavailable }
        }
        let sameCategory = edit.categoryId == session.categoryId
        if let id = edit.subjectId, !(sameCategory && id == session.subjectId) {
            guard try isActive(db, userId: userId, categoryId: edit.categoryId, id: id, kind: .subject) else {
                throw TimerError.invalidSubject
            }
        }
        if let id = edit.activityId, !(sameCategory && id == session.activityId) {
            guard try isActive(db, userId: userId, categoryId: edit.categoryId, id: id, kind: .activity) else {
                throw TimerError.invalidActivity
            }
        }
    }

    private static func isActive(_ db: Database, userId: UUID, categoryId: UUID, id: UUID, kind: SubcategoryKind) throws -> Bool {
        try Subcategory.live
            .filter(Column("id") == id.uuidString)
            .filter(Column("user_id") == userId.uuidString)
            .filter(Column("category_id") == categoryId.uuidString)
            .filter(Column("kind") == kind.rawValue)
            .filter(Column("archived_at") == nil)
            .fetchCount(db) == 1
    }
}
