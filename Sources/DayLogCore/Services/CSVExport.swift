import Foundation
import GRDB

/// Exports one profile's sessions as CSV (RFC 4180: comma separated, CRLF line ends, fields with commas, quotes or
/// line breaks quoted, quotes doubled). Times are local to the profile's time zone. Deleted sessions are left out;
/// a running session has an empty End and counts up to now.
///
/// Text that a spreadsheet would run as a formula (starting with =, +, -, @, tab or carriage return) gets a leading
/// apostrophe, so opening the file in Numbers or Excel never executes a note.
public final class CSVExporter {
    public static let header = [
        "Date", "Start", "End", "Minutes", "Duration", "Category", "Subject", "Activity", "Note", "Ended by", "Session ID",
    ]

    private let database: AppDatabase
    private let clock: AppClock

    public init(database: AppDatabase, clock: AppClock = SystemClock()) {
        self.database = database
        self.clock = clock
    }

    /// The whole CSV text, oldest session first.
    public func csv(for userId: UUID, timeZone: TimeZone) throws -> String {
        let now = clock.now()
        let rows: [[String]] = try database.writer.read { db in
            let sessions = try Session.live
                .filter(Column("user_id") == userId.uuidString)
                .order(Column("start_at"), Column("created_at"))
                .fetchAll(db)
            let names = try SummaryService.Names(db, userId: userId, sessions: sessions)
            return sessions.map { session in
                let details = names.details(session)
                let seconds = max(0, session.duration(now: now))
                return [
                    Self.format(session.startAt, "yyyy-MM-dd", timeZone),
                    Self.format(session.startAt, "HH:mm", timeZone),
                    session.endAt.map { Self.endText(start: session.startAt, end: $0, timeZone: timeZone) } ?? "",
                    String(seconds / 60),
                    TimeFormat.clock(seconds),
                    Self.safe(details.categoryName),
                    Self.safe(details.subjectName ?? ""),
                    Self.safe(details.activityName ?? ""),
                    Self.safe(session.note ?? ""),
                    Self.endedBy(session),
                    session.id.uuidString,
                ]
            }
        }
        return ([Self.header] + rows).map { $0.map(Self.escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Writes the CSV to a temporary file named for the profile and today, ready to share.
    public func writeFile(for user: User, timeZone: TimeZone, directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = directory.appendingPathComponent(Self.fileName(for: user.name, now: clock.now(), timeZone: timeZone))
        try Data(csv(for: user.id, timeZone: timeZone).utf8).write(to: url, options: .atomic)
        return url
    }

    /// "DayLog-Prak-2026-12-18.csv" (characters that are unsafe in file names become "-").
    public static func fileName(for name: String, now: Int64, timeZone: TimeZone) -> String {
        let cleaned = name.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "DayLog-\(trimmed.isEmpty ? "profile" : trimmed)-\(format(now, "yyyy-MM-dd", timeZone)).csv"
    }

    // MARK: Helpers

    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func safe(_ text: String) -> String {
        guard let first = text.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) else { return text }
        return "'" + text
    }

    private static func endText(start: Int64, end: Int64, timeZone: TimeZone) -> String {
        // Same day: "HH:mm"; a session that ends on a later day carries the date too.
        let sameDay = format(start, "yyyy-MM-dd", timeZone) == format(end, "yyyy-MM-dd", timeZone)
        return format(end, sameDay ? "HH:mm" : "yyyy-MM-dd HH:mm", timeZone)
    }

    private static func endedBy(_ session: Session) -> String {
        switch session.endReason {
        case nil: return "running"
        case .manual?: return "stopped"
        case .unansweredCheckIn?: return "unanswered check-in"
        }
    }

    private static func format(_ instant: Int64, _ pattern: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(instant)))
    }
}
