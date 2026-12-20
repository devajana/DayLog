import Foundation

/// Minimal string storage, so the "last active profile" can be kept in `UserDefaults` in the app
/// and in memory in tests.
public protocol KeyValueStore: AnyObject {
    func string(forKey key: String) -> String?
    func setString(_ value: String?, forKey key: String)
}

public final class UserDefaultsStore: KeyValueStore {
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    public func setString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

public final class InMemoryKeyValueStore: KeyValueStore {
    private var values: [String: String] = [:]

    public init() {}

    public func string(forKey key: String) -> String? { values[key] }

    public func setString(_ value: String?, forKey key: String) {
        values[key] = value
    }
}

/// Remembers which profile was last active, across app launches.
///
/// The stored id is never trusted: `resolve()` re-checks that it still points to a live profile
/// and forgets it if not (deleted profile, corrupted value).
public final class CurrentUserStore {
    public static let key = "daylog.currentUserID"

    private let store: KeyValueStore
    private let users: UserRepository

    public init(store: KeyValueStore, users: UserRepository) {
        self.store = store
        self.users = users
    }

    /// The raw remembered id, if the stored text is a valid UUID. Does not check the profile exists.
    public var storedUserID: UUID? {
        store.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    /// The remembered profile if it still exists; otherwise nil (and the stale value is forgotten).
    public func resolve() throws -> User? {
        guard store.string(forKey: Self.key) != nil else { return nil }
        guard let id = storedUserID, let user = try users.find(id: id) else {
            clear()
            return nil
        }
        return user
    }

    /// Remembers `id`. Throws `UserError.notFound` for an unknown or deleted profile.
    public func select(_ id: UUID) throws {
        guard try users.find(id: id) != nil else { throw UserError.notFound }
        store.setString(id.uuidString, forKey: Self.key)
    }

    public func clear() {
        store.setString(nil, forKey: Self.key)
    }
}
