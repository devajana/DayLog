import SwiftUI
import DayLogCore

/// Settings > Categories: the profile's categories. Drag to reorder (Edit), swipe to archive or delete,
/// tap to manage a category's subjects and activities. Archived categories are listed at the bottom.
struct CategoriesSettingsView: View {
    let categories: CategoriesController

    @State private var showingAdd = false
    @State private var pendingDelete: DayLogCore.Category?

    var body: some View {
        List {
            Section {
                ForEach(categories.active) { group in
                    NavigationLink {
                        CategoryDetailView(categories: categories, categoryId: group.id)
                    } label: {
                        CategoryLabel(category: group.category, detail: summary(group))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if categories.canDelete(group.id) {
                            Button(role: .destructive) {
                                pendingDelete = group.category
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        Button {
                            categories.archiveCategory(group.id)
                        } label: {
                            Label("Archive", systemImage: "archivebox")
                        }
                        .tint(.orange)
                    }
                }
                .onMove { offsets, destination in
                    categories.moveCategories(from: offsets, to: destination)
                }
                Button {
                    categories.errorMessage = nil
                    showingAdd = true
                } label: {
                    Label("Add category", systemImage: "plus")
                }
            } footer: {
                Text("Archive a category to hide it from Home and the timer. Its history stays. Only categories with no logged time can be deleted.")
            }

            if !categories.archived.isEmpty {
                Section("Archived") {
                    ForEach(categories.archived) { group in
                        HStack {
                            NavigationLink {
                                CategoryDetailView(categories: categories, categoryId: group.id)
                            } label: {
                                CategoryLabel(category: group.category, detail: nil)
                                    .opacity(0.6)
                            }
                            Button("Restore") { categories.restoreCategory(group.id) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .navigationTitle("Categories")
        .toolbar { EditButton() }
        .onAppear { categories.load() }
        .sheet(isPresented: $showingAdd) {
            CategoryFormView(categories: categories, editing: nil)
        }
        .confirmationDialog(
            "Delete this category?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { category in
            Button("Delete \(category.name)", role: .destructive) {
                categories.deleteCategory(category.id)
            }
        } message: { _ in
            Text("It has no logged time. Its subjects and activities are deleted too.")
        }
        .errorAlert(categories, suppressed: showingAdd)
    }

    private func summary(_ group: CategoryGroup) -> String {
        var parts: [String] = []
        if !group.subjects.isEmpty { parts.append("\(group.subjects.count) subject\(group.subjects.count == 1 ? "" : "s")") }
        if !group.activities.isEmpty { parts.append("\(group.activities.count) activit\(group.activities.count == 1 ? "y" : "ies")") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: ", ")
    }
}

/// Icon in the category's color, its name, and an optional detail line.
struct CategoryLabel: View {
    let category: DayLogCore.Category
    let detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: category.icon ?? "circle.fill")
                .foregroundStyle(Color(hex: category.color))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension View {
    /// Shows the controller's error message in an alert (unless a sheet that shows its own errors is open).
    func errorAlert(_ categories: CategoriesController, suppressed: Bool = false) -> some View {
        alert(
            "Couldn't do that",
            isPresented: Binding(
                get: { categories.errorMessage != nil && !suppressed },
                set: { if !$0 { categories.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(categories.errorMessage ?? "")
        }
    }
}
