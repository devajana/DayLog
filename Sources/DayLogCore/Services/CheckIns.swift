import Foundation
import Observation

/// Whether the app may show notifications.
public enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

/// One check-in notification to schedule. The app turns it into a `UNNotificationRequest`.
public struct CheckInRequest: Equatable, Sendable {
    public static let categoryIdentifier = "DAYLOG_CHECKIN"
    public static let stillGoingAction = "DAYLOG_STILL_GOING"
    public static let stopAction = "DAYLOG_STOP"

    public let identifier: String
    public let sessionId: UUID
    /// 1-based check-in number.
    public let number: Int
    /// UTC epoch seconds.
    public let fireAt: Int64
    public let title: String
    public let body: String

    /// "daylog.checkin.<SESSION-UUID>.<n>"
    public static func identifier(sessionId: UUID, number: Int) -> String {
        "daylog.checkin.\(sessionId.uuidString).\(number)"
    }

    /// The session and check-in number in an identifier, or nil if it is not one of ours.
    public static func parse(_ identifier: String) -> (sessionId: UUID, number: Int)? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "daylog", parts[1] == "checkin",
              let id = UUID(uuidString: String(parts[2])),
              let number = Int(parts[3]), number >= 1 else { return nil }
        return (id, number)
    }

    public static func isCheckIn(_ identifier: String) -> Bool {
        identifier.hasPrefix("daylog.checkin.")
    }
}

/// The notification system, as the check-in logic sees it. The app implements it with `UNUserNotificationCenter`;
/// tests use a fake.
@MainActor
public protocol NotificationScheduling: AnyObject {
    func permission() async -> NotificationPermission
    /// Shows the system prompt (only does anything the first time). Returns the resulting permission.
    func requestPermission() async -> NotificationPermission
    /// Identifiers of check-ins scheduled but not shown yet.
    func pendingIdentifiers() async -> [String]
    /// Identifiers of check-ins shown and still in Notification Center.
    func deliveredIdentifiers() async -> [String]
    func schedule(_ request: CheckInRequest) async throws
    /// Removes pending and delivered notifications with these identifiers.
    func remove(identifiers: [String]) async
}

/// Does nothing; for previews and as a safe default. Check-ins are off.
@MainActor
public final class NoNotifications: NotificationScheduling {
    public init() {}
    public func permission() async -> NotificationPermission { .notDetermined }
    public func requestPermission() async -> NotificationPermission { .notDetermined }
    public func pendingIdentifiers() async -> [String] { [] }
    public func deliveredIdentifiers() async -> [String] { [] }
    public func schedule(_ request: CheckInRequest) async throws {}
    public func remove(identifiers: [String]) async {}
}

/// Notification wording.
public enum CheckInText {
    /// "Still studying?", "Still working out?", or "Still on Music?" for other categories.
    public static func title(categoryName: String) -> String {
        switch categoryName.lowercased() {
        case "study": return "Still studying?"
        case "workout": return "Still working out?"
        default: return "Still on \(categoryName)?"
        }
    }

    /// "Study · Calculus · Lecture: 1h 30m so far." with the profile name first when several profiles share the phone.
    public static func body(details: SessionDetails, elapsed: Int64, profileName: String?) -> String {
        let prefix = profileName.map { "\($0): " } ?? ""
        return "\(prefix)\(details.title): \(TimeFormat.short(elapsed)) so far."
    }
}

/// Keeps check-in notifications in step with the database, and handles the answers.
///
/// - Exactly one check-in is scheduled per running session (every profile's), for its next due time.
/// - Anything else with a check-in identifier (stopped sessions, answered check-ins) is removed, pending or delivered.
/// - A check-in that is already due is never re-scheduled (it was shown, or the user swiped it away); the
///   unanswered rule takes over when its window ends.
/// - Without notification permission nothing is scheduled, and check-ins count as answered (`reconcile`).
@MainActor
@Observable
public final class CheckInScheduler {
    public private(set) var permission: NotificationPermission = .notDetermined
    /// False until the permission has been read once. Until then nobody may treat check-ins as "off", or a
    /// launch could count a missed check-in as answered.
    public private(set) var permissionLoaded = false
    /// Last scheduling problem, for Settings; nil when fine.
    public private(set) var lastError: String?
    /// Called after an answer or stop arrives from a notification, so screens can reload.
    public var onChange: (@MainActor () -> Void)?

    public var checkInsEnabled: Bool { permission == .granted }

    private let timer: TimerService
    private let users: UserRepository
    private let notifications: NotificationScheduling
    private let clock: AppClock

    public init(timer: TimerService, users: UserRepository, notifications: NotificationScheduling, clock: AppClock) {
        self.timer = timer
        self.users = users
        self.notifications = notifications
        self.clock = clock
    }

    /// Reads the current permission (the user may have changed it in iOS Settings).
    @discardableResult
    public func refreshPermission() async -> NotificationPermission {
        permission = await notifications.permission()
        permissionLoaded = true
        return permission
    }

    /// Asks once (the first time a timer starts). Afterwards just reports the current state.
    @discardableResult
    public func requestPermissionIfNeeded() async -> NotificationPermission {
        if await refreshPermission() == .notDetermined {
            permission = await notifications.requestPermission()
        }
        return permission
    }

    /// Applies the unanswered rule to every profile, then makes the scheduled notifications match the database.
    /// Call on launch, on foreground, and after any timer change.
    public func sync() async {
        if !permissionLoaded { await refreshPermission() }
        do {
            try timer.reconcileAll(checkInsEnabled: checkInsEnabled)
            let desired = checkInsEnabled ? try desiredRequests() : []
            let desiredIds = Set(desired.map(\.identifier))
            let pending = await notifications.pendingIdentifiers().filter(CheckInRequest.isCheckIn)
            let delivered = await notifications.deliveredIdentifiers().filter(CheckInRequest.isCheckIn)
            let stale = (pending + delivered).filter { !desiredIds.contains($0) }
            if !stale.isEmpty { await notifications.remove(identifiers: stale) }
            let present = Set(pending + delivered)
            let now = clock.now()
            for request in desired where !present.contains(request.identifier) && request.fireAt > now {
                try await notifications.schedule(request)
            }
            lastError = nil
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? "Check-ins could not be scheduled."
        }
    }

    /// A tap on a check-in notification: `action` is `CheckInRequest.stillGoingAction`, `.stopAction`, or anything
    /// else for a tap on the notification itself (which counts as "still going").
    public func handle(action: String, identifier: String) async {
        guard let (sessionId, number) = CheckInRequest.parse(identifier) else { return }
        do {
            if action == CheckInRequest.stopAction {
                try timer.stop(sessionId: sessionId)
            } else {
                try timer.answerCheckIn(sessionId: sessionId, checkIn: number)
            }
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
        }
        await sync()
        onChange?()
    }

    /// The notification each running session should have next.
    func desiredRequests() throws -> [CheckInRequest] {
        let profiles = try users.list()
        let names = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0.name) })
        let showName = profiles.count > 1
        return try timer.allRunningSessions().compactMap { session in
            guard let name = names[session.userId] else { return nil }  // profile deleted
            let details = try timer.details(for: session)
            let number = session.checkInsAnswered + 1
            let fireAt = session.checkInDueAt(number)
            return CheckInRequest(
                identifier: CheckInRequest.identifier(sessionId: session.id, number: number),
                sessionId: session.id,
                number: number,
                fireAt: fireAt,
                title: CheckInText.title(categoryName: details.categoryName),
                body: CheckInText.body(details: details, elapsed: fireAt - session.startAt, profileName: showName ? name : nil)
            )
        }
    }
}
