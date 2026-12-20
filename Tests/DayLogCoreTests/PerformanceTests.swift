import XCTest
import GRDB
@testable import DayLogCore

/// M7: a large history (10,000 sessions, about four years of heavy use) stays fast.
/// Limits are generous wall-clock budgets for a debug build; on a phone the release build is far faster.
final class PerformanceTests: XCTestCase {
    private static let count = 10_000

    private struct Kit {
        let r: Repos
        let p: SeededProfile
        let summaries: SummaryService
        let editor: SessionEditor
        let now: Int64
    }

    private func makeKit() throws -> Kit {
        let start: Int64 = 1_700_000_000
        let now = start + Int64(Self.count) * 3 * 3_600 + 3_600
        let r = try makeRepos(now: now)
        let p = try seedProfile(r)
        let rick = try seedProfile(r, name: "Rick")
        let words = ["calculus", "physics", "lecture", "run", "chapter", "notes", "exam", "review"]
        try r.db.writer.write { db in
            for i in 0..<Self.count {
                // One session every 3 hours, 1 to 2 hours long, alternating categories; every 10th has a note.
                let s = start + Int64(i) * 3 * 3_600
                let owner = i % 5 == 4 ? rick : p
                let session = Session(
                    userId: owner.user.id, categoryId: i % 2 == 0 ? owner.study.id : owner.workout.id,
                    startAt: s, endAt: s + 3_600 + Int64(i % 60) * 60, endReason: .manual,
                    note: i % 10 == 0 ? "\(words[i % words.count]) session \(i)" : nil, createdAt: s
                )
                try session.insert(db)
            }
        }
        return Kit(r: r, p: p, summaries: SummaryService(database: r.db, clock: r.clock),
                   editor: SessionEditor(database: r.db, clock: r.clock), now: now)
    }

    private func seconds(_ block: () throws -> Void) rethrows -> Double {
        let begin = Date()
        try block()
        return Date().timeIntervalSince(begin)
    }

    func testTenThousandSessionsStayFast() throws {
        let k = try makeKit()
        XCTAssertEqual(try rawCount(k.r.db, "SELECT COUNT(*) FROM sessions"), Self.count)
        let tz = TimeZone(identifier: "Asia/Kolkata")!

        var day: DaySummary?
        let dayTime = try seconds { day = try k.summaries.day(for: k.p.user.id, containing: k.now - 86_400, timeZone: tz) }
        var week: WeekSummary?
        let weekTime = try seconds { week = try k.summaries.week(for: k.p.user.id, containing: k.now, timeZone: tz, weekStartsOn: 2) }
        let oldWeekTime = try seconds { _ = try k.summaries.week(for: k.p.user.id, containing: k.now - 3 * 365 * 86_400, timeZone: tz, weekStartsOn: 2) }
        var results: [SessionDetails] = []
        let searchTime = try seconds { results = try k.editor.search(userId: k.p.user.id, query: "calc") }
        let overlapTime = try seconds { _ = try k.editor.overlaps(userId: k.p.user.id, start: k.now - 86_400, end: k.now) }

        XCTAssertGreaterThan(day?.sessions.count ?? 0, 0)
        XCTAssertGreaterThan(week?.total ?? 0, 0)
        XCTAssertEqual(results.count, SessionEditor.searchLimit, "capped list")
        XCTAssertTrue(results.allSatisfy { $0.session.userId == k.p.user.id })
        let report = String(format: "day %.3fs, week %.3fs, old week %.3fs, search %.3fs, overlaps %.3fs",
                            dayTime, weekTime, oldWeekTime, searchTime, overlapTime)
        print("PERF 10,000 sessions: \(report)")
        XCTAssertLessThan(dayTime, 0.5, report)
        XCTAssertLessThan(weekTime, 1.0, report)
        XCTAssertLessThan(oldWeekTime, 1.0, report)
        XCTAssertLessThan(searchTime, 0.5, report)
        XCTAssertLessThan(overlapTime, 0.5, report)
    }

    func testWeekTotalsMatchARawSumOverTheWholeHistory() throws {
        let k = try makeKit()
        let tz = TimeZone(identifier: "Asia/Kolkata")!
        // Walk every week from the first session to now and add up the week totals.
        var instant: Int64 = 1_700_000_000 - 7 * 86_400
        var total: Int64 = 0
        while instant <= k.now {
            total += try k.summaries.week(for: k.p.user.id, containing: instant, timeZone: tz, weekStartsOn: 2).total
            instant += 7 * 86_400
        }
        let raw = try k.r.db.writer.read {
            try Int64.fetchOne($0, sql: "SELECT SUM(end_at - start_at) FROM sessions WHERE user_id = ?", arguments: [k.p.user.id.uuidString])
        }
        XCTAssertEqual(total, raw, "every second counted exactly once across week boundaries")
    }
}
