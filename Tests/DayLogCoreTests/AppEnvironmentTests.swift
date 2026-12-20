import XCTest
import GRDB
@testable import DayLogCore

@MainActor
final class AppEnvironmentTests: XCTestCase {

    func testInMemoryEnvironmentWiresEverythingTogether() async throws {
        let clock = FixedClock(7_000)
        let env = try AppEnvironment.inMemory(clock: clock)
        env.activeUser.load()
        XCTAssertNil(env.activeUser.current)

        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        XCTAssertEqual(user.createdAt, 7_000, "The injected clock must be used")
        XCTAssertEqual(try env.users.list(), [user])
        XCTAssertEqual(try env.categories.categories(for: user.id).map(\.name), ["Study", "Workout"])
    }

    func testEnvironmentsAreIndependent() async throws {
        let a = try AppEnvironment.inMemory()
        let b = try AppEnvironment.inMemory()
        a.activeUser.create(name: "Prak")
        b.activeUser.load()
        XCTAssertEqual(try b.users.list(), [])
        XCTAssertNil(b.activeUser.current)
    }

    func testSharedKeyValueStoreCarriesTheLastProfileToANewEnvironmentOnTheSameDatabase() async throws {
        let kv = InMemoryKeyValueStore()
        let db = try AppDatabase.inMemory()
        let clock = FixedClock(1_000)
        let first = AppEnvironment(database: db, clock: clock, keyValueStore: kv)
        first.activeUser.load()
        first.activeUser.create(name: "Prak")

        let second = AppEnvironment(database: db, clock: clock, keyValueStore: kv)
        second.activeUser.load()
        XCTAssertEqual(second.activeUser.current?.name, "Prak")
    }
}
