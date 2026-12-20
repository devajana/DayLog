import SwiftUI
import UIKit
import DayLogCore

struct SettingsView: View {
    let env: AppEnvironment
    let controller: ActiveUserController
    let categories: CategoriesController
    let user: User

    @State private var renaming = false
    @State private var draftName = ""
    @State private var shortCheckIns = false
    @State private var prefs: PreferencesController
    @State private var pickingTimeZone = false
    @Environment(\.openURL) private var openURL

    init(env: AppEnvironment, controller: ActiveUserController, categories: CategoriesController, user: User) {
        self.env = env
        self.controller = controller
        self.categories = categories
        self.user = user
        _prefs = State(initialValue: env.preferencesController(for: user))
    }

    private var minutes: Int { prefs.checkInMinutes }

    private var checkInStatus: String {
        switch env.checkIns.permission {
        case .granted: return "On, every \(minutes) minutes"
        case .denied: return "Off"
        case .notDetermined: return "Not set up"
        }
    }

    private var checkInFooter: String {
        switch env.checkIns.permission {
        case .granted:
            return "A timer that isn't confirmed within \(minutes) minutes of a check-in ends at that check-in. A new interval applies to timers you start after changing it."
        case .denied:
            return "Notifications are off for DayLog, so timers run until you stop them. Turn them on in iOS Settings > DayLog > Notifications."
        case .notDetermined:
            return "Check-ins ask \u{201C}Still going?\u{201D} every \(minutes) minutes while a timer runs."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                profileSection
                categoriesSection
                checkInSection
                daysSection
                dataSection
                errorSection
            }
            .sheet(isPresented: $pickingTimeZone) {
                TimeZonePicker(selected: prefs.timeZone.identifier) { id in
                    prefs.setTimeZone(id)
                    pickingTimeZone = false
                }
            }
            .task {
                prefs.load()
                shortCheckIns = env.shortCheckIns
                await env.checkIns.refreshPermission()
            }
            .navigationTitle("Settings")
            .alert("Rename profile", isPresented: $renaming) {
                TextField("Name", text: $draftName)
                Button("Save") { controller.rename(user, to: draftName) }
                Button("Cancel", role: .cancel) {}
            }
            .alert(
                "Couldn't rename",
                isPresented: Binding(
                    get: { controller.errorMessage != nil && !renaming },
                    set: { if !$0 { controller.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.errorMessage ?? "")
            }
        }
    }

    // Form sections, kept separate so each one type-checks quickly.

    private var profileSection: some View {
        Section("Profile") {
            LabeledContent("Name", value: user.name)
            Button("Rename…") {
                draftName = user.name
                controller.errorMessage = nil
                renaming = true
            }
            Button("Switch user") {
                controller.switchUser()
            }
        }
    }

    private var categoriesSection: some View {
        Section {
            NavigationLink {
                CategoriesSettingsView(categories: categories)
            } label: {
                Label("Categories", systemImage: "square.grid.2x2")
            }
        } footer: {
            Text("Add, rename, reorder and archive categories, subjects and activities.")
        }
    }

    private var checkInSection: some View {
        Section {
            LabeledContent("Check-ins", value: checkInStatus)
            Picker("Ask every", selection: Binding(get: { prefs.checkInMinutes }, set: { prefs.setCheckInMinutes($0) })) {
                ForEach(PreferencesController.checkInChoices, id: \.self) { Text("\($0) minutes").tag($0) }
            }
            if env.checkIns.permission == .denied {
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if env.checkIns.permission == .notDetermined {
                Button("Turn on check-ins") {
                    Task {
                        await env.checkIns.requestPermissionIfNeeded()
                        await env.checkIns.sync()
                    }
                }
            }
            #if DEBUG
            Toggle("Check in every minute (testing)", isOn: $shortCheckIns)
                .onChange(of: shortCheckIns) { _, on in env.shortCheckIns = on }
            #endif
        } header: {
            Text("Check-ins")
        } footer: {
            Text(checkInFooter)
        }
    }

    private var daysSection: some View {
        Section {
            Picker("Week starts on", selection: Binding(get: { prefs.weekStartsOn }, set: { prefs.setWeekStart($0) })) {
                ForEach(PreferencesController.weekdayChoices, id: \.day) { Text($0.name).tag($0.day) }
            }
            Toggle("Use the phone's time zone", isOn: Binding(
                get: { prefs.followsPhoneTimeZone },
                set: { prefs.setTimeZone($0 ? nil : TimeZone.current.identifier) }
            ))
            if !prefs.followsPhoneTimeZone {
                Button {
                    pickingTimeZone = true
                } label: {
                    LabeledContent("Time zone", value: prefs.timeZone.identifier)
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text("Days and weeks")
        } footer: {
            Text("Days roll over at midnight in this time zone. Today and History use it.")
        }
    }

    private var dataSection: some View {
        Section {
            Button {
                prefs.exportCSV()
            } label: {
                Label("Export sessions as CSV", systemImage: "square.and.arrow.up")
            }
            if let url = prefs.exportURL {
                ShareLink(item: url) {
                    Label("Share \(url.lastPathComponent)", systemImage: "doc.text")
                }
            }
        } header: {
            Text("Your data")
        } footer: {
            Text("Every session of this profile, with local times, categories and notes. Opens in Numbers or Excel.")
        }
    }

    @ViewBuilder
    private var errorSection: some View {
        if let message = prefs.errorMessage {
            Section { Text(message).foregroundStyle(.red) }
        }
    }
}

/// Searchable list of time zones.
struct TimeZonePicker: View {
    let selected: String
    let onPick: (String) -> Void
    @State private var search = ""

    private var zones: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        guard !search.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_")) }
    }

    var body: some View {
        NavigationStack {
            List(zones, id: \.self) { id in
                Button {
                    onPick(id)
                } label: {
                    HStack {
                        Text(id.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        if id == selected { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                    }
                }
                .foregroundStyle(.primary)
            }
            .searchable(text: $search, prompt: "City or region")
            .navigationTitle("Time zone")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
