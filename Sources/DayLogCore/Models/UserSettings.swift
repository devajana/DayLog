import Foundation
import GRDB

/// Per-profile preferences, stored as JSON in `users.settings`. Every field is optional so older JSON keeps working
/// and unknown or broken JSON falls back to the defaults.
public struct UserSettings: Codable, Equatable, Sendable {
    /// IANA identifier (e.g. "Asia/Kolkata"); nil = follow the phone.
    public var timeZoneIdentifier: String?
    /// 1 = Sunday ... 7 = Saturday (Calendar's numbering); nil = Monday.
    public var weekStartsOn: Int?
    /// Minutes between check-ins for new timers; nil = 30.
    public var checkInMinutes: Int?

    public static let allowedCheckInMinutes = [15, 30, 45, 60]
    public static let defaultWeekStart = 2  // Monday

    public init(timeZoneIdentifier: String? = nil, weekStartsOn: Int? = nil, checkInMinutes: Int? = nil) {
        self.timeZoneIdentifier = timeZoneIdentifier
        self.weekStartsOn = weekStartsOn
        self.checkInMinutes = checkInMinutes
    }

    /// The profile's time zone (an unknown identifier falls back to `fallback`).
    public func timeZone(fallback: TimeZone = .current) -> TimeZone {
        timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? fallback
    }

    public var effectiveWeekStart: Int {
        guard let day = weekStartsOn, (1...7).contains(day) else { return Self.defaultWeekStart }
        return day
    }

    /// Seconds between check-ins for new timers.
    public var checkInInterval: Int64 {
        guard let minutes = checkInMinutes, Self.allowedCheckInMinutes.contains(minutes) else {
            return Session.defaultCheckInInterval
        }
        return Int64(minutes) * 60
    }

    public static func decode(_ json: String) -> UserSettings {
        (try? JSONDecoder().decode(UserSettings.self, from: Data(json.utf8))) ?? UserSettings()
    }

    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

public enum SettingsError: Error, Equatable, LocalizedError {
    case unknownTimeZone(String)
    case invalidWeekStart(Int)
    case invalidCheckInMinutes(Int)

    public var errorDescription: String? {
        switch self {
        case .unknownTimeZone(let id): return "Unknown time zone \u{201C}\(id)\u{201D}."
        case .invalidWeekStart: return "Pick a day of the week."
        case .invalidCheckInMinutes: return "Check-ins can be every 15, 30, 45 or 60 minutes."
        }
    }
}

extension User {
    public var preferences: UserSettings { UserSettings.decode(settings) }
}

extension UserRepository {
    /// Validates and saves the profile's settings (bumps `updated_at`).
    @discardableResult
    public func updateSettings(id: UUID, _ settings: UserSettings) throws -> User {
        if let tz = settings.timeZoneIdentifier, TimeZone(identifier: tz) == nil { throw SettingsError.unknownTimeZone(tz) }
        if let day = settings.weekStartsOn, !(1...7).contains(day) { throw SettingsError.invalidWeekStart(day) }
        if let minutes = settings.checkInMinutes, !UserSettings.allowedCheckInMinutes.contains(minutes) {
            throw SettingsError.invalidCheckInMinutes(minutes)
        }
        return try modifySettings(id: id, json: settings.encoded())
    }
}
