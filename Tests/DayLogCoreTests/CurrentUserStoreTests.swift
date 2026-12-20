import XCTest
import GRDB
@testable import DayLogCore

final class CurrentUserStoreTests: XCTestCase {

    private func makeStore(_ r: Repos, kv: KeyValueStore = InMemoryKeyValueStore()) -> CurrentUserStore {
        CurrentUserStore(store: kv, users: r.users)
    }

    func testNothingRememberedAtFirst() throws {
        let store = makeStore(try makeRepos())
        XCTAssertNil(store.storedUserID)
        XCTAssertNil(try store.resolve())
    }

    func testSelectThenResolveReturnsTheProfile() throws {
        let r = try makeRepos()
        let store = makeStore(r)
        let user = try r.users.create(name: "Prak")
        try store.select(user.id)
        XCTAssertEqual(store.storedUserID, user.id)
        XCTAssertEqual(try store.resolve(), user)
    }

    func testSelectingAnotherProfileReplacesTheRememberedOne() throws {
        let r = try makeRepos()
        let store = makeStore(r)
        let a = try r.users.create(name: "Amy")
        let b = try r.users.create(name: "Bob")
        try store.select(a.id)
        try store.select(b.id)
        XCTAssertEqual(try store.resolve(), b, "The last active profile wins")
    }

    func testSelectUnknownProfileThrowsAndRemembersNothing() throws {
        let r = try makeRepos()
        let kv = InMemoryKeyValueStore()
        let store = makeStore(r, kv: kv)
        XCTAssertThrowsUserError(try store.select(UUID()), .notFound)
        XCTAssertNil(kv.string(forKey: CurrentUserStore.key))
    }

    func testSelectDeletedProfileThrowsAndKeepsThePreviousChoice() throws {
        let r = try makeRepos()
        let store = makeStore(r)
        let keep = try r.users.create(name: "Keep")
        let drop = try r.users.create(name: "Drop")
        try store.select(keep.id)
        try r.users.softDelete(id: drop.id)
        XCTAssertThrowsUserError(try store.select(drop.id), .notFound)
        XCTAssertEqual(try store.resolve(), keep)
    }

    func testRememberedProfileThatWasDeletedResolvesToNilAndIsForgotten() throws {
        let r = try makeRepos()
        let kv = InMemoryKeyValueStore()
        let store = makeStore(r, kv: kv)
        let user = try r.users.create(name: "Prak")
        try store.select(user.id)
        try r.users.softDelete(id: user.id)
        XCTAssertNil(try store.resolve())
        XCTAssertNil(kv.string(forKey: CurrentUserStore.key), "The stale id must be cleared")
        XCTAssertNil(store.storedUserID)
    }

    func testCorruptedStoredValueIsIgnoredAndCleared() throws {
        let r = try makeRepos()
        let kv = InMemoryKeyValueStore()
        kv.setString("this-is-not-a-uuid", forKey: CurrentUserStore.key)
        let store = makeStore(r, kv: kv)
        XCTAssertNil(store.storedUserID)
        XCTAssertNil(try store.resolve())
        XCTAssertNil(kv.string(forKey: CurrentUserStore.key))
    }

    func testStoredIdOfAnUnknownProfileIsIgnoredAndCleared() throws {
        let r = try makeRepos()
        let kv = InMemoryKeyValueStore()
        kv.setString(UUID().uuidString, forKey: CurrentUserStore.key)
        let store = makeStore(r, kv: kv)
        XCTAssertNil(try store.resolve())
        XCTAssertNil(kv.string(forKey: CurrentUserStore.key))
    }

    func testClearForgetsTheProfile() throws {
        let r = try makeRepos()
        let store = makeStore(r)
        try store.select(try r.users.create(name: "Prak").id)
        store.clear()
        XCTAssertNil(try store.resolve())
    }

    func testStoredValueIsPlainUppercaseUUIDText() throws {
        let r = try makeRepos()
        let kv = InMemoryKeyValueStore()
        let store = makeStore(r, kv: kv)
        let user = try r.users.create(name: "Prak")
        try store.select(user.id)
        XCTAssertEqual(kv.string(forKey: CurrentUserStore.key), user.id.uuidString)
    }

    // MARK: Relaunch

    /// Simulates quitting and reopening the app: a brand new database connection to the same file,
    /// new repository and store objects, and a new `UserDefaults` instance on the same suite.
    func testLastActiveProfileIsRememberedAcrossRelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent("daylog.sqlite")
        let suite = "daylog.tests.\(UUID().uuidString)"
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let clock = FixedClock(1_000)

        var lastActive: User?
        do {  // first launch
            let db = try AppDatabase.onDisk(at: url)
            let users = UserRepository(database: db, clock: clock)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let store = CurrentUserStore(store: UserDefaultsStore(defaults), users: users)
            let amy = try users.create(name: "Amy")
            let bob = try users.create(name: "Bob")
            try store.select(amy.id)
            try store.select(bob.id)
            lastActive = bob
        }

        do {  // second launch
            let db = try AppDatabase.onDisk(at: url)
            let users = UserRepository(database: db, clock: clock)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let store = CurrentUserStore(store: UserDefaultsStore(defaults), users: users)
            XCTAssertEqual(try store.resolve(), lastActive)
            XCTAssertEqual(try users.list().map(\.name), ["Amy", "Bob"])
            XCTAssertEqual(try CategoryRepository(database: db).categories(for: try XCTUnwrap(lastActive).id).count, 2)
        }
    }

    func testUserDefaultsStoreReadsWritesAndRemoves() throws {
        let suite = "daylog.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = UserDefaultsStore(try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertNil(store.string(forKey: "k"))
        store.setString("v", forKey: "k")
        XCTAssertEqual(store.string(forKey: "k"), "v")
        store.setString(nil, forKey: "k")
        XCTAssertNil(store.string(forKey: "k"))
    }

    func testInMemoryStoreReadsWritesAndRemoves() {
        let store = InMemoryKeyValueStore()
        XCTAssertNil(store.string(forKey: "k"))
        store.setString("v", forKey: "k")
        XCTAssertEqual(store.string(forKey: "k"), "v")
        store.setString(nil, forKey: "k")
        XCTAssertNil(store.string(forKey: "k"))
    }
}
