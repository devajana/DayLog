import SwiftUI
import DayLogCore

struct CreateProfileView: View {
    let controller: ActiveUserController

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var nameFieldFocused: Bool

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .focused($nameFieldFocused)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit(create)
                } footer: {
                    if let message = controller.errorMessage {
                        Text(message).foregroundStyle(.red)
                    } else {
                        Text("Up to \(UserRepository.maxNameLength) characters. Each profile has its own categories and logs.")
                    }
                }
            }
            .navigationTitle("New profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .disabled(!canCreate)
                }
            }
            .onAppear {
                controller.errorMessage = nil
                nameFieldFocused = true
            }
        }
    }

    private func create() {
        guard canCreate else { return }
        if controller.create(name: name) {
            dismiss()
        }
    }
}
