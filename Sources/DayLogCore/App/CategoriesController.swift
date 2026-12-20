import Foundation
import Observation

/// One category with its sub categories, as the screens show it.
public struct CategoryGroup: Identifiable, Equatable {
    public let category: Category
    /// Active subjects, in display order.
    public let subjects: [Subcategory]
    /// Active activities, in display order.
    public let activities: [Subcategory]
    /// Archived subjects and activities, in display order.
    public let archivedSubcategories: [Subcategory]

    public var id: UUID { category.id }

    public func items(_ kind: SubcategoryKind) -> [Subcategory] {
        kind == .subject ? subjects : activities
    }
}

/// Colors and SF Symbols offered when adding or editing a category.
public enum CategoryStyle {
    public static let colors = [
        "#3340C4", "#E8742F", "#16A34A", "#DC2626", "#CA8A04",
        "#0891B2", "#2563EB", "#9333EA", "#DB2777", "#475569",
    ]
    public static let icons = [
        "book.fill", "figure.run", "graduationcap.fill", "laptopcomputer", "pencil",
        "music.note", "paintbrush.fill", "dumbbell.fill", "figure.walk", "bicycle",
        "brain.head.profile", "briefcase.fill", "leaf.fill", "heart.fill", "star.fill",
    ]
}

/// Everything the category settings screens and Home need for the signed-in profile.
///
/// Like `ActiveUserController`, the views only bind to this; all the logic is here and unit-tested.
/// Every action reloads the lists from the database and returns whether it worked; failures become a
/// readable `errorMessage` instead of throwing.
@MainActor
@Observable
public final class CategoriesController {
    public static func promptDismissedKey(for userId: UUID) -> String {
        "daylog.firstSubjectPromptDismissed.\(userId.uuidString)"
    }

    public let userId: UUID
    /// Active categories with their sub categories, in display order.
    public private(set) var active: [CategoryGroup] = []
    /// Archived categories with their sub categories.
    public private(set) var archived: [CategoryGroup] = []
    /// Categories and sub categories that sessions use: these can be archived but not deleted.
    public private(set) var idsWithHistory: Set<UUID> = []
    /// The category for the "Add your first subject" prompt, or nil when the prompt should not show.
    public private(set) var firstSubjectCategory: Category?
    /// The profile chose "Not now" on the prompt (remembered across launches).
    public private(set) var firstSubjectPromptDismissed = false
    public var errorMessage: String?

    private let repository: CategoryRepository
    private let store: KeyValueStore

    public init(userId: UUID, repository: CategoryRepository, store: KeyValueStore) {
        self.userId = userId
        self.repository = repository
        self.store = store
    }

    // MARK: Reading

    @discardableResult
    public func load() -> Bool {
        perform {}
    }

    public func group(for categoryId: UUID) -> CategoryGroup? {
        active.first { $0.id == categoryId } ?? archived.first { $0.id == categoryId }
    }

    /// Delete is offered only for items no session uses; the rest can only be archived.
    public func canDelete(_ id: UUID) -> Bool {
        !idsWithHistory.contains(id)
    }

    // MARK: First-run prompt

    public var showsFirstSubjectPrompt: Bool {
        firstSubjectCategory != nil && !firstSubjectPromptDismissed
    }

    /// "Not now": the prompt doesn't come back for this profile.
    public func dismissFirstSubjectPrompt() {
        store.setString("1", forKey: Self.promptDismissedKey(for: userId))
        firstSubjectPromptDismissed = true
    }

    @discardableResult
    public func addFirstSubject(name: String) -> Bool {
        guard let category = firstSubjectCategory else { return false }
        return addSubcategory(categoryId: category.id, kind: .subject, name: name)
    }

    // MARK: Categories

    @discardableResult
    public func addCategory(name: String, color: String, icon: String?) -> Bool {
        perform { _ = try repository.addCategory(userId: userId, name: name, color: color, icon: icon) }
    }

    @discardableResult
    public func renameCategory(_ id: UUID, to name: String) -> Bool {
        perform { _ = try repository.renameCategory(userId: userId, id: id, to: name) }
    }

    @discardableResult
    public func updateAppearance(_ id: UUID, color: String, icon: String?) -> Bool {
        perform { _ = try repository.updateCategoryAppearance(userId: userId, id: id, color: color, icon: icon) }
    }

    @discardableResult
    public func archiveCategory(_ id: UUID) -> Bool {
        perform { _ = try repository.archiveCategory(userId: userId, id: id) }
    }

    @discardableResult
    public func restoreCategory(_ id: UUID) -> Bool {
        perform { _ = try repository.restoreCategory(userId: userId, id: id) }
    }

    @discardableResult
    public func deleteCategory(_ id: UUID) -> Bool {
        perform { try repository.deleteCategory(userId: userId, id: id) }
    }

    /// Drag-to-reorder of the active categories (offsets as SwiftUI's `onMove` gives them).
    @discardableResult
    public func moveCategories(from offsets: IndexSet, to destination: Int) -> Bool {
        let ids = Self.reordered(active.map(\.id), moving: offsets, to: destination)
        return perform { try repository.reorderCategories(userId: userId, orderedIds: ids) }
    }

    // MARK: Subjects and activities

    @discardableResult
    public func addSubcategory(categoryId: UUID, kind: SubcategoryKind, name: String) -> Bool {
        perform { _ = try repository.addSubcategory(userId: userId, categoryId: categoryId, kind: kind, name: name) }
    }

    @discardableResult
    public func renameSubcategory(_ id: UUID, to name: String) -> Bool {
        perform { _ = try repository.renameSubcategory(userId: userId, id: id, to: name) }
    }

    @discardableResult
    public func archiveSubcategory(_ id: UUID) -> Bool {
        perform { _ = try repository.archiveSubcategory(userId: userId, id: id) }
    }

    @discardableResult
    public func restoreSubcategory(_ id: UUID) -> Bool {
        perform { _ = try repository.restoreSubcategory(userId: userId, id: id) }
    }

    @discardableResult
    public func deleteSubcategory(_ id: UUID) -> Bool {
        perform { try repository.deleteSubcategory(userId: userId, id: id) }
    }

    @discardableResult
    public func moveSubcategories(categoryId: UUID, kind: SubcategoryKind, from offsets: IndexSet, to destination: Int) -> Bool {
        let current = group(for: categoryId)?.items(kind).map(\.id) ?? []
        let ids = Self.reordered(current, moving: offsets, to: destination)
        return perform {
            try repository.reorderSubcategories(userId: userId, categoryId: categoryId, kind: kind, orderedIds: ids)
        }
    }

    // MARK: Helpers

    /// Same result as SwiftUI's `move(fromOffsets:toOffset:)`: `destination` is an index in the original array.
    /// (Re-implemented here because that method lives in SwiftUI, which the tested package doesn't import.)
    public static func reordered<T>(_ items: [T], moving offsets: IndexSet, to destination: Int) -> [T] {
        let valid = offsets.filter { $0 >= 0 && $0 < items.count }
        let moving = valid.map { items[$0] }
        let end = min(max(destination, 0), items.count)
        let before = (0..<end).filter { !valid.contains($0) }.map { items[$0] }
        let after = (end..<items.count).filter { !valid.contains($0) }.map { items[$0] }
        return before + moving + after
    }

    private func reload() throws {
        let all = try repository.categories(for: userId, includeArchived: true)
        let groups = try all.map { category -> CategoryGroup in
            let subs = try repository.subcategories(for: userId, categoryId: category.id, includeArchived: true)
            let live = subs.filter { $0.archivedAt == nil }
            return CategoryGroup(
                category: category,
                subjects: live.filter { $0.kind == .subject },
                activities: live.filter { $0.kind == .activity },
                archivedSubcategories: subs.filter { $0.archivedAt != nil }
            )
        }
        active = groups.filter { $0.category.archivedAt == nil }
        archived = groups.filter { $0.category.archivedAt != nil }
        idsWithHistory = try repository.idsWithHistory(for: userId)
        firstSubjectCategory = try repository.firstSubjectPromptCategory(for: userId)
        firstSubjectPromptDismissed = store.string(forKey: Self.promptDismissedKey(for: userId)) != nil
    }

    /// Runs `work`, then reloads everything (also after a failure, so the screen never shows stale data).
    private func perform(_ work: () throws -> Void) -> Bool {
        var failure: Error?
        do { try work() } catch { failure = error }
        do { try reload() } catch { failure = failure ?? error }
        if let failure {
            errorMessage = (failure as? LocalizedError)?.errorDescription ?? "Something went wrong. Please try again."
            return false
        }
        errorMessage = nil
        return true
    }
}
