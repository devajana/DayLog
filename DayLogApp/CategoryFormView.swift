import SwiftUI
import DayLogCore

/// Sheet to add a category, or to edit an existing category's name, color and icon.
struct CategoryFormView: View {
    let categories: CategoriesController
    /// nil = add a new category.
    let editing: DayLogCore.Category?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var color: String
    @State private var icon: String?

    init(categories: CategoriesController, editing: DayLogCore.Category?) {
        self.categories = categories
        self.editing = editing
        _name = State(initialValue: editing?.name ?? "")
        _color = State(initialValue: editing?.color ?? CategoryStyle.colors[2])
        _icon = State(initialValue: editing?.icon ?? CategoryStyle.icons[2])
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private let grid = [GridItem(.adaptive(minimum: 44), spacing: 12)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                } footer: {
                    if let message = categories.errorMessage {
                        Text(message).foregroundStyle(.red)
                    } else {
                        Text("Up to \(CategoryRepository.maxNameLength) characters.")
                    }
                }

                Section("Color") {
                    LazyVGrid(columns: grid, spacing: 12) {
                        ForEach(CategoryStyle.colors, id: \.self) { hex in
                            Button {
                                color = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 32, height: 32)
                                    .overlay {
                                        if hex == color {
                                            Image(systemName: "checkmark").foregroundStyle(.white).font(.caption.bold())
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hex == color ? "Selected color \(hex)" : "Color \(hex)")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Icon") {
                    LazyVGrid(columns: grid, spacing: 12) {
                        ForEach(CategoryStyle.icons, id: \.self) { symbol in
                            Button {
                                icon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 40, height: 40)
                                    .foregroundStyle(symbol == icon ? Color.white : Color(hex: color))
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(symbol == icon ? Color(hex: color) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(editing == nil ? "New category" : "Edit category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave)
                }
            }
            .onAppear { categories.errorMessage = nil }
        }
    }

    private func save() {
        guard canSave else { return }
        let ok: Bool
        if let editing {
            // Rename only if the name changed, so a color-only edit can't fail on the name.
            let renamed = name == editing.name || categories.renameCategory(editing.id, to: name)
            ok = renamed && categories.updateAppearance(editing.id, color: color, icon: icon)
        } else {
            ok = categories.addCategory(name: name, color: color, icon: icon)
        }
        if ok { dismiss() }
    }
}
