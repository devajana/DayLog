import Foundation
import Observation

/// Settings > Preferences for one profile: check-in interval, first day of the week, time zone, and CSV export.
@MainActor
@Observable
public final class PreferencesController {
    public let userId: UUID
    public private(set) var settings = UserSettings()
    public var errorMessage: String?
    /// The last exported file, for the share sheet.
    public private(set) var exportURL: URL?

    private let users: UserRepository
    private let exporter: CSVExporter
    private let fallbackTimeZone: TimeZone
    private let exportDirectory: URL

    public init(
        userId: UUID, users: UserRepository, exporter: CSVExporter, fallbackTimeZone: TimeZone = .current,
        exportDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.userId = userId
        self.users = users
        self.exporter = exporter
        self.fallbackTimeZone = fallbackTimeZone
        self.exportDirectory = exportDirectory
    }

    public static let checkInChoices = UserSettings.allowedCheckInMinutes
    /// Calendar weekday numbers with their names, Sunday first.
    public static let weekdayChoices: [(day: Int, name: String)] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar.weekdaySymbols.enumerated().map { ($0.offset + 1, $0.element) }
    }()

    public var checkInMinutes: Int { Int(settings.checkInInterval / 60) }
    public var weekStartsOn: Int { settings.effectiveWeekStart }
    public var timeZone: TimeZone { settings.timeZone(fallback: fallbackTimeZone) }
    /// True when the profile follows the phone's time zone.
    public var followsPhoneTimeZone: Bool { settings.timeZoneIdentifier == nil }

    @discardableResult
    public func load() -> Bool {
        do {
            guard let user = try users.find(id: userId) else { throw UserError.notFound }
            settings = user.preferences
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your settings."
            return false
        }
    }

    /// Applies to timers started from now on; running and past sessions keep their interval.
    @discardableResult
    public func setCheckInMinutes(_ minutes: Int) -> Bool {
        var next = settings
        next.checkInMinutes = minutes == 30 ? nil : minutes
        return save(next)
    }

    @discardableResult
    public func setWeekStart(_ day: Int) -> Bool {
        var next = settings
        next.weekStartsOn = day == UserSettings.defaultWeekStart ? nil : day
        return save(next)
    }

    /// nil follows the phone.
    @discardableResult
    public func setTimeZone(_ identifier: String?) -> Bool {
        var next = settings
        next.timeZoneIdentifier = identifier
        return save(next)
    }

    /// Writes the CSV file and keeps its URL for sharing.
    @discardableResult
    public func exportCSV() -> URL? {
        do {
            guard let user = try users.find(id: userId) else { throw UserError.notFound }
            let url = try exporter.writeFile(for: user, timeZone: timeZone, directory: exportDirectory)
            exportURL = url
            errorMessage = nil
            return url
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't export your sessions."
            return nil
        }
    }

    private func save(_ next: UserSettings) -> Bool {
        do {
            settings = try users.updateSettings(id: userId, next).preferences
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't save that setting."
            return false
        }
    }
}
