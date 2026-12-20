import SwiftUI
import DayLogCore

/// One category: edit its name, color and icon, and manage its subjects and activities
/// (add, rename by tapping, drag to reorder in Edit mode, swipe to archive or delete, restore archived ones).
struct CategoryDetailView: View {
    let categories: CategoriesController
    let categoryId: UUID

    /// What the name alert is for.
    private enum NamePrompt: Identifiable {
        case add(SubcategoryKind)
        case rename(Subcategory)

        var id: String {
            switch self {
            case .add(let kind): return "add-\(kind.rawValue)"
            case .rename(let item): return "rename-\(item.id.uuidString)"
            }
        }

        var title: String {
            switch self {
            case .add(let kind): return "New \(kind.singularName)"
            case .rename(let item): return "Rename \u{201C}\(item.name)\u{201D}"
            }
        }
    }

    @State private var editingCategory = false
    @State private var prompt: NamePrompt?
    @State private var draftName = ""
    @State private var pendingDelete: Subcategory?

    var body: some View {
        Group {
            if let group = categories.group(for: categoryId) {
                content(group)
            } else {
                ContentUnavailableView("Category not found", systemImage: "questionmark.folder")
            }
        }
        .onAppear { categories.load() }
    }

    private func content(_ group: CategoryGroup) -> some View {
        List {
            Section {
                CategoryLabel(category: group.category, detail: nil)
                Button("Edit name, color and icon…") {
                    categories.errorMessage = nil
                    editingCategory = true
                }
                if group.category.archivedAt != nil {
                    Button("Restore this category") { categories.restoreCategory(group.id) }
                }
            } footer: {
                if group.category.archivedAt != nil {
                    Text("This category is archived: it is hidden from Home and the timer, and its history is kept.")
                }
            }

            ForEach(SubcategoryKind.allCases, id: \.self) { kind in
                subcategorySection(group, kind: kind)
            }

            if !group.archivedSubcategories.isEmpty {
                Section("Archived") {
                    ForEach(group.archivedSubcategories) { item in
                        HStack {
                            Text(item.name).foregroundStyle(.secondary)
                            Text(item.kind == .subject ? "Subject" : "Activity")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Button("Restore") { categories.restoreSubcategory(item.id) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .navigationTitle(group.category.name)
        .toolbar { EditButton() }
        .sheet(isPresented: $editingCategory) {
            CategoryFormView(categories: categories, editing: group.category)
        }
        .alert(
            prompt?.title ?? "",
            isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
            presenting: prompt
        ) { current in
            TextField("Name", text: $draftName)
                .textInputAutocapitalization(.words)
            Button("Save") { save(current, in: group) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete this item?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { item in
            Button("Delete \(item.name)", role: .destructive) { categories.deleteSubcategory(item.id) }
        } message: { _ in
            Text("It has no logged time, so nothing in your history changes.")
        }
        .errorAlert(categories, suppressed: editingCategory || prompt != nil)
    }

    private func subcategorySection(_ group: CategoryGroup, kind: SubcategoryKind) -> some View {
        Section {
            ForEach(group.items(kind)) { item in
                Button {
                    draftName = item.name
                    categories.errorMessage = nil
                    prompt = .rename(item)
                } label: {
                    Text(item.name).foregroundStyle(.primary)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if categories.canDelete(item.id) {
                        Button(role: .destructive) {
                            pendingDelete = item
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    Button {
                        categories.archiveSubcategory(item.id)
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .tint(.orange)
                }
            }
            .onMove { offsets, destination in
                categories.moveSubcategories(categoryId: group.id, kind: kind, from: offsets, to: destination)
            }
            Button {
                draftName = ""
                categories.errorMessage = nil
                prompt = .add(kind)
            } label: {
                Label("Add \(kind.singularName)", systemImage: "plus")
            }
        } header: {
            Text(kind.pluralTitle)
        } footer: {
            if kind == .subject && group.subjects.isEmpty {
                Text("Subjects are what you study, like Calculus or Physics.")
            } else if kind == .activity && group.activities.isEmpty {
                Text("Activities are how you spend the time, like Lecture or Run.")
            }
        }
    }

    private func save(_ prompt: NamePrompt, in group: CategoryGroup) {
        switch prompt {
        case .add(let kind):
            categories.addSubcategory(categoryId: group.id, kind: kind, name: draftName)
        case .rename(let item):
            categories.renameSubcategory(item.id, to: draftName)
        }
    }
}
