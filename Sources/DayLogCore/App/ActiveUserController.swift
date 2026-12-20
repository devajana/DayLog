import Foundation
import Observation

/// Everything the profile picker and the rest of the app need to know about "who is using the app".
///
/// The SwiftUI views bind to this and contain no logic of their own, so all of it is unit-tested.
/// Errors never throw out of here: they become a user-readable `errorMessage`.
@MainActor
@Observable
public final class ActiveUserController {
    /// All live profiles, oldest first.
    public private(set) var users: [User] = []
    /// The profile currently using the app; nil means "show the picker".
    public private(set) var current: User?
    /// A message for the screen to show, or nil.
    public var errorMessage: String?

    private let repository: UserRepository
    private let store: CurrentUserStore

    public init(repository: UserRepository, store: CurrentUserStore) {
        self.repository = repository
        self.store = store
    }

    /// Call at launch: loads the profile list and re-enters the last active profile if it still exists.
    @discardableResult
    public func load() -> Bool {
        perform {
            users = try repository.list()
            current = try store.resolve()
        }
    }

    /// Enter a profile and remember it for next launch.
    @discardableResult
    public func select(_ user: User) -> Bool {
        perform {
            try store.select(user.id)
            current = try repository.find(id: user.id)
        }
    }

    /// Create a profile (with its default categories) and enter it.
    @discardableResult
    public func create(name: String) -> Bool {
        perform {
            let user = try repository.create(name: name)
            try store.select(user.id)
            users = try repository.list()
            current = user
        }
    }

    /// Back to the picker. The last active profile stays remembered until another one is chosen,
    /// so relaunching the app re-enters it.
    public func switchUser() {
        current = nil
        errorMessage = nil
    }

    @discardableResult
    public func rename(_ user: User, to name: String) -> Bool {
        perform {
            let updated = try repository.rename(id: user.id, to: name)
            users = try repository.list()
            if current?.id == user.id { current = updated }
        }
    }

    /// Deletes a profile and all of its data (soft delete). If it was active, back to the picker.
    @discardableResult
    public func delete(_ user: User) -> Bool {
        perform {
            try repository.softDelete(id: user.id)
            if store.storedUserID == user.id { store.clear() }
            if current?.id == user.id { current = nil }
            users = try repository.list()
        }
    }

    private func perform(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Something went wrong. Please try again."
            return false
        }
    }
}
