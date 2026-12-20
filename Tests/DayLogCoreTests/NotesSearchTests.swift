import XCTest
import GRDB
@testable import DayLogCore

/// M7: migration v4 (FTS5 notes index) and note search.
final class NotesSearchTests: XCTestCase {
    private let now: Int64 = 100_000

    private struct Kit {
        let r: Repos
        let p: SeededProfile
        let editor: SessionEditor
        let timer: TimerService
    }

    private func makeKit() throws -> Kit {
        let r = try makeRepos(now: now)
        return Kit(r: r, p: try seedProfile(r), editor: SessionEditor(database: r.db, clock: r.clock),
                   timer: TimerService(database: r.db, clock: r.clock))
    }

    @discardableResult
    private func session(_ k: Kit, start: Int64, note: String?, user: SeededProfile? = nil) throws -> Session {
        let owner = user ?? k.p
        let s = try insertSession(k.r, user: owner.user, category: owner.study, start: start, end: start + 60)
        if let note { try k.timer.setNote(userId: owner.user.id, sessionId: s.id, note: note) }
        return s
    }

    private func search(_ k: Kit, _ q: String) throws -> [UUID] {
        try k.editor.search(userId: k.p.user.id, query: q).map(\.id)
    }

    // MARK: Migration

    func testUpgradingFromV3IndexesExistingNotes() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.makeConfiguration())
        try AppDatabase.migrator.migrate(queue, upTo: Migrations.v3Identifier)
        let user = User(name: "Prak", createdAt: 1)
        let study = Category(userId: user.id, name: "Study", color: "#000000", createdAt: 1)
        let a = Session(userId: user.id, categoryId: study.id, startAt: 10, endAt: 20, endReason: .manual, note: "Integration by parts", createdAt: 10)
        let b = Session(userId: user.id, categoryId: study.id, startAt: 30, endAt: 40, endReason: .manual, createdAt: 30)
        try queue.write { db in
            try user.insert(db)
            try study.insert(db)
            try a.insert(db)
            try b.insert(db)
        }
        let upgraded = try AppDatabase(queue)
        let applied = try queue.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
        XCTAssertEqual(applied, Migrations.allIdentifiers)
        let editor = SessionEditor(database: upgraded, clock: FixedClock(100))
        XCTAssertEqual(try editor.search(userId: user.id, query: "integr").map(\.id), [a.id])
        try upgraded.writer.read { db in
            XCTAssertEqual(try Session.fetchAll(db).count, 2, "no data lost")
        }
    }

    func testSchemaHasTheIndexAndItsTriggers() throws {
        let k = try makeKit()
        let names = try k.r.db.writer.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE name LIKE 'sessions_fts%' AND type IN ('table', 'trigger') ORDER BY name")
        }
        for expected in ["sessions_fts", "sessions_fts_ad", "sessions_fts_ai", "sessions_fts_au"] {
            XCTAssertTrue(names.contains(expected), "missing \(expected) in \(names)")
        }
    }

    // MARK: Matching

    func testPrefixCaseAndAccentInsensitive() throws {
        let k = try makeKit()
        let a = try session(k, start: 1_000, note: "Calculus: Chapter 4, limits")
        let b = try session(k, start: 2_000, note: "Café run with Rick")
        XCTAssertEqual(try search(k, "calc"), [a.id])
        XCTAssertEqual(try search(k, "CHAPTER"), [a.id])
        XCTAssertEqual(try search(k, "cafe"), [b.id], "accents are ignored")
        XCTAssertEqual(try search(k, "café"), [b.id])
        XCTAssertEqual(try search(k, "ulus"), [], "matches word starts, not the middle of words")
    }

    func testEveryWordMustMatchAndNewestComesFirst() throws {
        let k = try makeKit()
        let a = try session(k, start: 1_000, note: "physics lecture notes")
        let b = try session(k, start: 3_000, note: "physics problem set")
        try session(k, start: 2_000, note: "chemistry lecture")
        XCTAssertEqual(try search(k, "physics"), [b.id, a.id])
        XCTAssertEqual(try search(k, "physics lec"), [a.id])
        XCTAssertEqual(try search(k, "lecture physics"), [a.id], "word order doesn't matter")
    }

    func testQueryOperatorsAndPunctuationAreTreatedAsText() throws {
        let k = try makeKit()
        let a = try session(k, start: 1_000, note: "ran 5k AND felt OK (finally)")
        for q in ["\"ran", "ran*", "ran OR", "NOT ran", "(finally", "5k)", "AND", "-felt", "note:ran", "ran^", "{ran}"] {
            XCTAssertNoThrow(try k.editor.search(userId: k.p.user.id, query: q), q)
        }
        XCTAssertEqual(try search(k, "(finally)"), [a.id])
        XCTAssertEqual(try search(k, "and"), [a.id], "AND is a word here, not an operator")
        XCTAssertEqual(try search(k, "5k"), [a.id])
    }

    func testEmptyOrPunctuationOnlyQueryReturnsNothing() throws {
        let k = try makeKit()
        try session(k, start: 1_000, note: "anything")
        XCTAssertEqual(try search(k, ""), [])
        XCTAssertEqual(try search(k, "   "), [])
        XCTAssertEqual(try search(k, "*\"()-"), [])
        XCTAssertNil(SessionEditor.matchExpression(" ** "))
        XCTAssertEqual(SessionEditor.matchExpression("calc \"lec"), "\"calc\"* \"lec\"*")
    }

    // MARK: Scope

    func testDeletedSessionsAndOtherProfilesAreNeverFound() throws {
        let k = try makeKit()
        let rick = try seedProfile(k.r, name: "Rick")
        let mine = try session(k, start: 1_000, note: "secret plan")
        try session(k, start: 2_000, note: "secret plan", user: rick)
        let gone = try session(k, start: 3_000, note: "secret plan")
        try k.editor.delete(userId: k.p.user.id, sessionId: gone.id)
        XCTAssertEqual(try search(k, "secret"), [mine.id])
        try k.editor.restore(userId: k.p.user.id, sessionId: gone.id)
        XCTAssertEqual(try search(k, "secret"), [gone.id, mine.id], "undo brings it back to search")
    }

    // MARK: Staying in sync

    func testIndexFollowsNoteEditsAndClears() throws {
        let k = try makeKit()
        let s = try session(k, start: 1_000, note: "old words")
        XCTAssertEqual(try search(k, "old"), [s.id])
        try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "new words")
        XCTAssertEqual(try search(k, "old"), [])
        XCTAssertEqual(try search(k, "new"), [s.id])
        var edit = SessionEdit(try k.editor.session(userId: k.p.user.id, id: s.id).session)
        edit.note = "edited in history"
        try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(try search(k, "new"), [])
        XCTAssertEqual(try search(k, "history"), [s.id])
        try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: nil)
        XCTAssertEqual(try search(k, "history"), [])
    }

    func testOtherUpdatesLeaveTheIndexAlone() throws {
        let k = try makeKit()
        let s = try session(k, start: 1_000, note: "keep me")
        var edit = SessionEdit(try k.editor.session(userId: k.p.user.id, id: s.id).session)
        edit.startAt = 900
        try k.editor.save(userId: k.p.user.id, sessionId: s.id, edit)
        XCTAssertEqual(try search(k, "keep"), [s.id])
        XCTAssertEqual(try k.r.db.writer.read { try String.fetchAll($0, sql: "SELECT rowid FROM sessions_fts WHERE sessions_fts MATCH 'keep'") }.count, 1,
                       "no duplicate index rows")
    }

    func testHardDeleteRemovesFromTheIndex() throws {
        let k = try makeKit()
        let s = try session(k, start: 1_000, note: "temporary")
        try k.r.db.writer.write { try $0.execute(sql: "DELETE FROM sessions WHERE id = ?", arguments: [s.id.uuidString]) }
        XCTAssertEqual(try search(k, "temporary"), [])
        try k.r.db.writer.write { try $0.execute(sql: "INSERT INTO sessions_fts(sessions_fts) VALUES ('integrity-check')") }
    }

    func testRebuildRepairsAnIndexThatFellOutOfStep() throws {
        let k = try makeKit()
        let s = try session(k, start: 1_000, note: "first")
        try k.r.db.writer.write { db in
            try db.execute(sql: "DROP TRIGGER sessions_fts_au")
            try db.execute(sql: "UPDATE sessions SET note = 'second' WHERE id = ?", arguments: [s.id.uuidString])
        }
        XCTAssertEqual(try search(k, "second"), [], "out of step without the trigger")
        try k.editor.rebuildSearchIndex()
        XCTAssertEqual(try search(k, "second"), [s.id])
        XCTAssertEqual(try search(k, "first"), [])
    }

    func testResultsAreLimited() throws {
        let k = try makeKit()
        for i in 0..<5 { try session(k, start: Int64(1_000 + i * 100), note: "repeat") }
        XCTAssertEqual(try k.editor.search(userId: k.p.user.id, query: "repeat", limit: 3).count, 3)
        XCTAssertEqual(SessionEditor.searchLimit, 200)
    }

    func testResultsCarryNames() throws {
        let k = try makeKit()
        let calculus = try k.r.categories.addSubcategory(userId: k.p.user.id, categoryId: k.p.study.id, kind: .subject, name: "Calculus")
        let s = try insertSession(k.r, user: k.p.user, category: k.p.study, subject: calculus, start: 1_000, end: 2_000)
        try k.timer.setNote(userId: k.p.user.id, sessionId: s.id, note: "derivatives")
        XCTAssertEqual(try k.editor.search(userId: k.p.user.id, query: "deriv").first?.title, "Study \u{00B7} Calculus")
    }
}
