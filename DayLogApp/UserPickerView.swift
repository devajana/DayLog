import SwiftUI
import DayLogCore

struct UserPickerView: View {
    let controller: ActiveUserController

    @State private var showingCreate = false
    @State private var pendingDelete: User?

    var body: some View {
        NavigationStack {
            Group {
                if controller.users.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("Who's logging?")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingCreate = true
                    } label: {
                        Label("New profile", systemImage: "person.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showingCreate) {
                CreateProfileView(controller: controller)
            }
            .confirmationDialog(
                "Delete this profile?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { user in
                Button("Delete \(user.name) and all its data", role: .destructive) {
                    controller.delete(user)
                }
            } message: { _ in
                Text("The profile and everything logged under it will be removed.")
            }
            .alert(
                "Couldn't do that",
                isPresented: Binding(
                    get: { controller.errorMessage != nil && !showingCreate },
                    set: { if !$0 { controller.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.errorMessage ?? "")
            }
        }
    }

    private var profileList: some View {
        List {
            Section {
                ForEach(controller.users) { user in
                    Button {
                        controller.select(user)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.tint)
                            Text(user.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = user
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            } footer: {
                Text("Swipe a profile to delete it.")
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No profiles yet", systemImage: "person.crop.circle.badge.plus")
        } description: {
            Text("Create a profile to start logging your study and workout time.")
        } actions: {
            Button("Create your first profile") {
                showingCreate = true
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
