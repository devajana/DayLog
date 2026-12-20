import Foundation
import UserNotifications
import DayLogCore

/// Connects the check-in logic in DayLogCore to iOS notifications (`UNUserNotificationCenter`).
///
/// Uses the completion-handler APIs and passes only plain values across threads, so it builds cleanly with
/// strict concurrency checking. All the decisions (what to schedule, what an answer means) live in
/// `CheckInScheduler`, which is unit-tested; this class only translates.
@MainActor
final class NotificationCenterAdapter: NSObject, NotificationScheduling, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()

    /// Set by the app once the environment exists; answers from notifications are passed to it.
    weak var scheduler: CheckInScheduler?

    override init() {
        super.init()
        let stillGoing = UNNotificationAction(
            identifier: CheckInRequest.stillGoingAction, title: "Still going", options: []
        )
        let stop = UNNotificationAction(
            identifier: CheckInRequest.stopAction, title: "Stop", options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: CheckInRequest.categoryIdentifier, actions: [stillGoing, stop],
            intentIdentifiers: [], options: []
        )
        center.setNotificationCategories([category])
        center.delegate = self
    }

    // MARK: NotificationScheduling

    func permission() async -> NotificationPermission {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: Self.map(settings.authorizationStatus))
            }
        }
    }

    func requestPermission() async -> NotificationPermission {
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
        return await permission()
    }

    func pendingIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.map(\.identifier))
            }
        }
    }

    func deliveredIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { notifications in
                continuation.resume(returning: notifications.map(\.request.identifier))
            }
        }
    }

    func schedule(_ request: CheckInRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = .default
        content.categoryIdentifier = CheckInRequest.categoryIdentifier
        let seconds = max(1, TimeInterval(request.fireAt) - Date().timeIntervalSince1970)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let notification = UNNotificationRequest(identifier: request.identifier, content: content, trigger: trigger)
        let failure: String? = await withCheckedContinuation { continuation in
            center.add(notification) { error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
        if let failure { throw SchedulingError(message: failure) }
    }

    func remove(identifiers: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A check-in that fires while the app is open is still shown, with its buttons.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// "Still going", "Stop", or a tap on the notification. iOS keeps the app awake until this returns.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let identifier = response.notification.request.identifier
        await handle(action: action, identifier: identifier)
    }

    private func handle(action: String, identifier: String) async {
        await scheduler?.handle(action: action, identifier: identifier)
    }

    // MARK: Helpers

    nonisolated private static func map(_ status: UNAuthorizationStatus) -> NotificationPermission {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .granted  // authorized, provisional, ephemeral
        }
    }

    struct SchedulingError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
