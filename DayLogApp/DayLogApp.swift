import SwiftUI
import DayLogCore

@main
struct DayLogApp: App {
    private let launch: Result<AppEnvironment, Error>
    /// Created at launch, before any notification answer can arrive (it is the notification center's delegate).
    private let notifications: NotificationCenterAdapter

    init() {
        let notifications = NotificationCenterAdapter()
        let result = Result { try AppEnvironment.live(notifications: notifications) }
        // Load profiles before the first screen is drawn, so the picker never flashes
        // when the last active profile is re-entered automatically.
        if case .success(let environment) = result {
            notifications.scheduler = environment.checkIns
            environment.activeUser.load()
        }
        self.notifications = notifications
        launch = result
    }

    var body: some Scene {
        WindowGroup {
            switch launch {
            case .success(let environment):
                RootView(env: environment)
            case .failure(let error):
                StartupErrorView(error: error)
            }
        }
    }
}

/// Shown only if the database file cannot be opened (for example, a full disk).
struct StartupErrorView: View {
    let error: Error

    var body: some View {
        ContentUnavailableView(
            "DayLog couldn't start",
            systemImage: "exclamationmark.triangle",
            description: Text("The database could not be opened.\n\(error.localizedDescription)")
        )
    }
}
