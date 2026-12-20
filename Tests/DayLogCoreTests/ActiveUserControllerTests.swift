import XCTest
import GRDB
@testable import DayLogCore

@MainActor
final class ActiveUserControllerTests: XCTestCase {

    /// A database and key-value store that survive "relaunches": `newController()` builds a fresh
    /// controller over the same data, like the app starting again.
    @MainActor private struct Kit {
        let r: Repos
        let kv: InMemoryKeyValueStore

        func newController() -> ActiveUserController {
            ActiveUserController(
                repository: r.users,
                store: CurrentUserStore(store: kv, users: r.users)
            )
        }
    }

    private func makeKit() throws -> Kit {
        Kit(r: try makeRepos(), kv: InMemoryKeyValueStore())
    }

    // MARK: Launch

    func testFreshInstallHasNoProfilesAndNoCurrentProfile() async throws {
        let c = try makeKit().newController()
        XCTAssertTrue(c.load())
        XCTAssertEqual(c.users, [])
        XCTAssertNil(c.current)
        XCTAssertNil(c.errorMessage)
    }

    func testCreatingTheFirstProfileEntersItAndSeedsItsCategories() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        XCTAssertTrue(c.create(name: "Prak"))
        let user = try XCTUnwrap(c.current)
        XCTAssertEqual(user.name, "Prak")
        XCTAssertEqual(c.users, [user])
        XCTAssertNil(c.errorMessage)
        XCTAssertEqual(try kit.r.categories.categories(for: user.id).map(\.name), ["Study", "Workout"])
    }

    func testRelaunchReEntersTheLastActiveProfile() async throws {
        let kit = try makeKit()
        let first = kit.newController()
        first.load()
        first.create(name: "Amy")
        first.create(name: "Bob")

        let relaunched = kit.newController()
        relaunched.load()
        XCTAssertEqual(relaunched.current?.name, "Bob")
        XCTAssertEqual(relaunched.users.map(\.name), ["Amy", "Bob"])
    }

    // MARK: Switching

    func testSwitchingProfilesChangesTheCurrentProfileAndWhichDataIsVisible() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let amy = try XCTUnwrap(c.users.first { $0.name == "Amy" })
        let bob = try XCTUnwrap(c.users.first { $0.name == "Bob" })
        XCTAssertEqual(c.current, bob)

        c.switchUser()
        XCTAssertNil(c.current, "Switch user returns to the picker")
        XCTAssertEqual(c.users.count, 2)

        XCTAssertTrue(c.select(amy))
        XCTAssertEqual(c.current, amy)
        let seen = try kit.r.categories.categories(for: try XCTUnwrap(c.current).id)
        XCTAssertTrue(seen.allSatisfy { $0.userId == amy.id })
        XCTAssertFalse(seen.contains { $0.userId == bob.id })
    }

    func testSwitchUserKeepsTheLastProfileRememberedForNextLaunch() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        c.switchUser()
        XCTAssertNil(c.current)

        let relaunched = kit.newController()
        relaunched.load()
        XCTAssertEqual(relaunched.current?.name, "Amy")
    }

    func testSelectingAnotherProfileIsRememberedInsteadOfThePreviousOne() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        c.switchUser()
        c.select(try XCTUnwrap(c.users.first { $0.name == "Amy" }))

        let relaunched = kit.newController()
        relaunched.load()
        XCTAssertEqual(relaunched.current?.name, "Amy")
    }

    func testSwitchUserClearsAnyErrorMessage() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "")
        XCTAssertNotNil(c.errorMessage)
        c.switchUser()
        XCTAssertNil(c.errorMessage)
    }

    // MARK: Errors

    func testCreatingADuplicateNameFailsWithAMessageAndChangesNothing() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Prak")
        let before = c.current
        XCTAssertFalse(c.create(name: "prak"))
        XCTAssertEqual(c.errorMessage, "There is already a profile called \u{201C}prak\u{201D}.")
        XCTAssertEqual(c.current, before)
        XCTAssertEqual(c.users.count, 1)
    }

    func testCreatingWithAnEmptyNameShowsAMessage() async throws {
        let c = try makeKit().newController()
        c.load()
        XCTAssertFalse(c.create(name: "   "))
        XCTAssertEqual(c.errorMessage, "Please enter a name.")
        XCTAssertNil(c.current)
    }

    func testASuccessfulActionClearsThePreviousError() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "")
        XCTAssertNotNil(c.errorMessage)
        XCTAssertTrue(c.create(name: "Prak"))
        XCTAssertNil(c.errorMessage)
    }

    func testSelectingAProfileDeletedElsewhereFailsGracefully() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let amy = try XCTUnwrap(c.users.first { $0.name == "Amy" })
        let bob = try XCTUnwrap(c.current)
        try kit.r.users.softDelete(id: amy.id)   // deleted behind the controller's back
        XCTAssertFalse(c.select(amy))
        XCTAssertEqual(c.errorMessage, "That profile no longer exists.")
        XCTAssertEqual(c.current, bob, "A failed switch must not change who is signed in")
    }

    func testUnexpectedDatabaseErrorsBecomeAGenericMessageAndCreateNothing() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        try await kit.r.db.writer.write { try $0.execute(sql: "DROP TABLE subcategories") }
        XCTAssertFalse(c.create(name: "Prak"))
        XCTAssertEqual(c.errorMessage, "Something went wrong. Please try again.")
        XCTAssertNil(c.current)
        XCTAssertEqual(try rawCount(kit.r.db, "SELECT COUNT(*) FROM users"), 0)
    }

    // MARK: Rename

    func testRenamingTheCurrentProfileUpdatesCurrentAndTheList() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Prak")
        let user = try XCTUnwrap(c.current)
        XCTAssertTrue(c.rename(user, to: "Prakruthi"))
        XCTAssertEqual(c.current?.name, "Prakruthi")
        XCTAssertEqual(c.users.map(\.name), ["Prakruthi"])
    }

    func testRenamingAnotherProfileLeavesCurrentAlone() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let amy = try XCTUnwrap(c.users.first { $0.name == "Amy" })
        let bob = try XCTUnwrap(c.current)
        XCTAssertTrue(c.rename(amy, to: "Amelia"))
        XCTAssertEqual(c.current, bob)
        XCTAssertEqual(c.users.map(\.name), ["Amelia", "Bob"])
    }

    func testRenamingToATakenNameShowsAMessage() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let amy = try XCTUnwrap(c.users.first { $0.name == "Amy" })
        XCTAssertFalse(c.rename(amy, to: "Bob"))
        XCTAssertEqual(c.errorMessage, "There is already a profile called \u{201C}Bob\u{201D}.")
        XCTAssertEqual(c.users.map(\.name), ["Amy", "Bob"])
    }

    // MARK: Delete

    func testDeletingTheCurrentProfileReturnsToThePickerAndForgetsIt() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let bob = try XCTUnwrap(c.current)
        XCTAssertTrue(c.delete(bob))
        XCTAssertNil(c.current)
        XCTAssertEqual(c.users.map(\.name), ["Amy"])

        let relaunched = kit.newController()
        relaunched.load()
        XCTAssertNil(relaunched.current, "A deleted profile must not be re-entered at next launch")
        XCTAssertEqual(relaunched.users.map(\.name), ["Amy"])
    }

    func testDeletingAnotherProfileKeepsTheCurrentOne() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Amy")
        c.create(name: "Bob")
        let amy = try XCTUnwrap(c.users.first { $0.name == "Amy" })
        let bob = try XCTUnwrap(c.current)
        XCTAssertTrue(c.delete(amy))
        XCTAssertEqual(c.current, bob)
        XCTAssertEqual(c.users, [bob])
    }

    func testDeletingTheRememberedProfileFromThePickerForgetsIt() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        let amy = try XCTUnwrap(c.current)
        c.switchUser()
        XCTAssertTrue(c.delete(amy))

        let relaunched = kit.newController()
        relaunched.load()
        XCTAssertNil(relaunched.current)
        XCTAssertEqual(relaunched.users, [])
    }

    func testDeletingAnAlreadyDeletedProfileShowsAMessage() async throws {
        let kit = try makeKit()
        let c = kit.newController()
        c.load()
        c.create(name: "Amy")
        let amy = try XCTUnwrap(c.current)
        try kit.r.users.softDelete(id: amy.id)
        XCTAssertFalse(c.delete(amy))
        XCTAssertEqual(c.errorMessage, "That profile no longer exists.")
    }

    func testDeletedProfilesNameCanBeUsedAgainFromTheController() async throws {
        let c = try makeKit().newController()
        c.load()
        c.create(name: "Prak")
        c.delete(try XCTUnwrap(c.current))
        XCTAssertTrue(c.create(name: "Prak"))
        XCTAssertEqual(c.current?.name, "Prak")
    }
}
