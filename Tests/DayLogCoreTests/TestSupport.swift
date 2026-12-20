import XCTest
import GRDB
@testable import DayLogCore

/// A fresh in-memory database with one user and the two seed categories.
struct Fixture {
    let db: AppDatabase
    let user: User
    let study: Category
    let workout: Category
}

func makeFixture(now: Int64 = 1_000) throws -> Fixture {
    let db = try AppDatabase.inMemory()
    let user = User(name: "Prak", createdAt: now)
    let study = Category(userId: user.id, name: "Study", color: "#4F46E5", icon: "book.fill", createdAt: now)
    let workout = Category(userId: user.id, name: "Workout", color: "#16A34A", icon: "figure.run", sortOrder: 1, createdAt: now)
    try db.writer.write { db in
        try user.insert(db)
        try study.insert(db)
        try workout.insert(db)
    }
    return Fixture(db: db, user: user, study: study, workout: workout)
}

/// Asserts the expression fails with a SQLite constraint error (CHECK, UNIQUE, FOREIGN KEY, ...).
func XCTAssertConstraintViolation<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
        guard let dbError = error as? DatabaseError else {
            XCTFail("Expected a DatabaseError, got \(error)", file: file, line: line)
            return
        }
        XCTAssertEqual(dbError.resultCode, .SQLITE_CONSTRAINT, "\(dbError)", file: file, line: line)
    }
}

// MARK: - Milestone 2 helpers

/// Repositories over a fresh in-memory database with a controllable clock.
struct Repos {
    let db: AppDatabase
    let clock: FixedClock
    let users: UserRepository
    let categories: CategoryRepository
}

func makeRepos(now: Int64 = 1_000) throws -> Repos {
    let db = try AppDatabase.inMemory()
    let clock = FixedClock(now)
    return Repos(
        db: db, clock: clock,
        users: UserRepository(database: db, clock: clock),
        categories: CategoryRepository(database: db, clock: clock)
    )
}

/// Asserts the expression throws exactly this `UserError`.
func XCTAssertThrowsUserError<T>(
    _ expression: @autoclosure () throws -> T,
    _ expected: UserError,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
        XCTAssertEqual(error as? UserError, expected, "\(error)", file: file, line: line)
    }
}

/// Number of rows a raw query returns in its first column (e.g. `SELECT COUNT(*) FROM users`).
func rawCount(_ db: AppDatabase, _ sql: String) throws -> Int {
    try db.writer.read { try Int.fetchOne($0, sql: sql) } ?? -1
}

// MARK: - Milestone 3 helpers

/// Asserts the expression throws exactly this `CategoryError`.
func XCTAssertThrowsCategoryError<T>(
    _ expression: @autoclosure () throws -> T,
    _ expected: CategoryError,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
        XCTAssertEqual(error as? CategoryError, expected, "\(error) \(message)", file: file, line: line)
    }
}

/// A profile created through the repository (so it has the seeded defaults), with handles on them.
struct SeededProfile {
    let user: User
    let study: Category
    let workout: Category

    func activity(_ name: String, in r: Repos) throws -> Subcategory {
        let all = try r.categories.subcategories(for: user.id, categoryId: study.id, includeArchived: true)
            + r.categories.subcategories(for: user.id, categoryId: workout.id, includeArchived: true)
        return try XCTUnwrap(all.first { $0.name == name && $0.kind == .activity }, "no activity \(name)")
    }
}

func seedProfile(_ r: Repos, name: String = "Prak") throws -> SeededProfile {
    let user = try r.users.create(name: name)
    let cats = try r.categories.categories(for: user.id)
    return SeededProfile(
        user: user,
        study: try XCTUnwrap(cats.first { $0.name == "Study" }),
        workout: try XCTUnwrap(cats.first { $0.name == "Workout" })
    )
}

/// Inserts a session directly (the timer service arrives in M4).
@discardableResult
func insertSession(
    _ r: Repos, user: User, category: Category,
    subject: Subcategory? = nil, activity: Subcategory? = nil,
    start: Int64 = 100, end: Int64? = 200
) throws -> Session {
    let session = Session(
        userId: user.id, categoryId: category.id, subjectId: subject?.id, activityId: activity?.id,
        startAt: start, endAt: end, endReason: end == nil ? nil : .manual, createdAt: start
    )
    try r.db.writer.write { try session.insert($0) }
    return session
}
