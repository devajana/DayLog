import SwiftUI
import DayLogCore

/// Picker when nobody is signed in, the main app otherwise.
struct RootView: View {
    let env: AppEnvironment

    var body: some View {
        Group {
            if let user = env.activeUser.current {
                HomeView(env: env, user: user)
                    // A new identity per profile, so switching profiles rebuilds Home with that profile's data.
                    .id(user.id)
            } else {
                UserPickerView(controller: env.activeUser)
            }
        }
        .animation(.default, value: env.activeUser.current?.id)
    }
}
