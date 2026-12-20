import XCTest
import GRDB
@testable import DayLogCore

/// Minimal RFC 4180 reader for checking the export (quoted fields, doubled quotes, CRLF, line breaks in quotes).
func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var chars = Array(text)
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if quoted {
            if c == "\"" {
                if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
            } else {
                field.append(c)
            }
        } else if c == "\"" {
            quoted = true
        } else if c == "," {
            row.append(field); field = ""
        } else if c == "\r\n" || c == "\n" || c == "\r" {
            // Swift treats CRLF as one Character.
            row.append(field); field = ""
            rows.append(row); row = []
        } else {
            field.append(c)
        }
        i += 1
    }
    if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
    chars.removeAll()
    return rows
}

/// M8: per-profile check-in interval, preferences, CSV export.
final class CheckInIntervalSettingTests: XCTestCase {
    func testProfileIntervalAppliesToNewTimersOnly() throws {
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        let rick = try seedProfile(r, name: "Rick")
        let timer = TimerService(database: r.db, clock: r.clock)
        let before = try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id))
        XCTAssertEqual(before.checkInInterval, 1_800, "default 30 minutes")
        _ = try r.users.updateSettings(id: p.user.id, UserSettings(checkInMinutes: 45))
        r.clock.set(11_000)
        let after = try timer.stopAndStart(userId: p.user.id, StartRequest(categoryId: p.workout.id)).started
        XCTAssertEqual(after.checkInInterval, 2_700)
        XCTAssertEqual(try r.db.writer.read { try Session.filter(Column("id") == before.id.uuidString).fetchOne($0) }?.checkInInterval,
                       1_800, "the stopped session keeps its interval")
        XCTAssertEqual(try timer.start(userId: rick.user.id, StartRequest(categoryId: rick.study.id)).checkInInterval, 1_800,
                       "another profile is unaffected")
    }

    func testDebugOverrideWinsOverTheProfileSetting() throws {
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        _ = try r.users.updateSettings(id: p.user.id, UserSettings(checkInMinutes: 15))
        let timer = TimerService(database: r.db, clock: r.clock)
        timer.checkInIntervalOverride = 60
        XCTAssertEqual(try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id)).checkInInterval, 60)
        timer.checkInIntervalOverride = nil
        r.clock.set(10_010)
        XCTAssertEqual(try timer.stopAndStart(userId: p.user.id, StartRequest(categoryId: p.workout.id)).started.checkInInterval, 900)
    }

    func testABrokenSettingFallsBackToTheDefault() throws {
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        try r.db.writer.write {
            try $0.execute(sql: "UPDATE users SET settings = ? WHERE id = ?", arguments: [#"{"checkInMinutes":7}"#, p.user.id.uuidString])
        }
        let timer = TimerService(database: r.db, clock: r.clock)
        XCTAssertEqual(try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id)).checkInInterval, 1_800)
    }

    func testCheckInsFollowTheProfileInterval() async throws {
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        _ = try r.users.updateSettings(id: p.user.id, UserSettings(checkInMinutes: 15))
        let timer = TimerService(database: r.db, clock: r.clock)
        let s = try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id))
        let fake = await FakeNotifications()
        let scheduler = await CheckInScheduler(timer: timer, users: r.users, notifications: fake, clock: r.clock)
        await scheduler.sync()
        let fireAt = await fake.pending.values.first?.fireAt
        XCTAssertEqual(fireAt, s.startAt + 900)
        // Unanswered: ends at the first 15-minute check-in.
        r.clock.set(10_000 + 900 + 901)
        let ended = try timer.reconcile(userId: p.user.id, userIsOpeningApp: false, checkInsEnabled: true)
        XCTAssertEqual(ended?.endAt, 10_900)
    }
}

@MainActor
final class PreferencesControllerTests: XCTestCase {
    private func makeKit() throws -> (Repos, SeededProfile, PreferencesController, URL) {
        let r = try makeRepos(now: 1_781_000_000)
        let p = try seedProfile(r)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = PreferencesController(userId: p.user.id, users: r.users, exporter: CSVExporter(database: r.db, clock: r.clock),
                                      fallbackTimeZone: TimeZone(identifier: "Asia/Kolkata")!, exportDirectory: dir)
        c.load()
        return (r, p, c, dir)
    }

    func testDefaults() async throws {
        let (_, _, c, _) = try makeKit()
        XCTAssertEqual(c.checkInMinutes, 30)
        XCTAssertEqual(c.weekStartsOn, 2)
        XCTAssertTrue(c.followsPhoneTimeZone)
        XCTAssertEqual(c.timeZone.identifier, "Asia/Kolkata")
        XCTAssertEqual(PreferencesController.checkInChoices, [15, 30, 45, 60])
        XCTAssertEqual(PreferencesController.weekdayChoices.first?.name, "Sunday")
        XCTAssertEqual(PreferencesController.weekdayChoices.count, 7)
    }

    func testChangesAreSavedAndDefaultsStoredAsNothing() async throws {
        let (r, p, c, _) = try makeKit()
        XCTAssertTrue(c.setCheckInMinutes(60))
        XCTAssertTrue(c.setWeekStart(1))
        XCTAssertTrue(c.setTimeZone("Europe/London"))
        XCTAssertEqual(try r.users.find(id: p.user.id)?.preferences,
                       UserSettings(timeZoneIdentifier: "Europe/London", weekStartsOn: 1, checkInMinutes: 60))
        XCTAssertFalse(c.followsPhoneTimeZone)
        c.setCheckInMinutes(30)
        c.setWeekStart(2)
        c.setTimeZone(nil)
        XCTAssertEqual(try r.users.find(id: p.user.id)?.preferences, UserSettings(), "back to defaults")
        XCTAssertEqual(try r.users.find(id: p.user.id)?.settings, "{}")
    }

    func testInvalidValuesAreRejectedWithAMessage() async throws {
        let (r, p, c, _) = try makeKit()
        XCTAssertFalse(c.setCheckInMinutes(20))
        XCTAssertEqual(c.errorMessage, SettingsError.invalidCheckInMinutes(20).errorDescription)
        XCTAssertFalse(c.setWeekStart(8))
        XCTAssertFalse(c.setTimeZone("Mars/Base"))
        XCTAssertNotNil(c.errorMessage)
        XCTAssertEqual(try r.users.find(id: p.user.id)?.preferences, UserSettings(), "nothing saved")
        XCTAssertTrue(c.setWeekStart(7))
        XCTAssertNil(c.errorMessage)
    }

    func testExportWritesAFile() async throws {
        let (r, p, c, dir) = try makeKit()
        try insertSession(r, user: p.user, category: p.study, start: 1_780_990_000, end: 1_780_993_600)
        let url = try XCTUnwrap(c.exportCSV())
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path)
        XCTAssertEqual(url.lastPathComponent, "DayLog-Prak-2026-06-09.csv")
        XCTAssertEqual(c.exportURL, url)
        let rows = parseCSV(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1][5], "Study")
    }

    func testMissingProfileShowsAMessage() async throws {
        let r = try makeRepos()
        let c = PreferencesController(userId: UUID(), users: r.users, exporter: CSVExporter(database: r.db, clock: r.clock))
        XCTAssertFalse(c.load())
        XCTAssertNotNil(c.errorMessage)
        XCTAssertNil(c.exportCSV())
    }

    func testEnvironmentBuildsPreferences() async throws {
        let env = try AppEnvironment.inMemory(clock: FixedClock(1_000))
        XCTAssertTrue(env.activeUser.create(name: "Prak"))
        let user = try XCTUnwrap(env.activeUser.current)
        let c = env.preferencesController(for: user)
        c.setCheckInMinutes(15)
        let study = try XCTUnwrap(try env.categories.categories(for: user.id).first)
        XCTAssertEqual(try env.timer.start(userId: user.id, StartRequest(categoryId: study.id)).checkInInterval, 900)
    }
}

final class CSVExportTests: XCTestCase {
    private let tz = TimeZone(identifier: "Asia/Kolkata")!  // UTC+5:30

    private func t(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return Int64(c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    func testRowsMatchTheDatabase() throws {
        let r = try makeRepos(now: t(2026, 6, 10, 20))
        let p = try seedProfile(r)
        let calculus = try r.categories.addSubcategory(userId: p.user.id, categoryId: p.study.id, kind: .subject, name: "Calculus")
        let lecture = try p.activity("Lecture", in: r)
        let timer = TimerService(database: r.db, clock: r.clock)
        let a = try insertSession(r, user: p.user, category: p.study, subject: calculus, activity: lecture, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 10, 25))
        try timer.setNote(userId: p.user.id, sessionId: a.id, note: "Limits, \"epsilon\" proofs\nand more")
        let auto = Session(userId: p.user.id, categoryId: p.workout.id, startAt: t(2026, 6, 9, 23, 30), endAt: t(2026, 6, 10, 0, 0),
                           endReason: .unansweredCheckIn, createdAt: t(2026, 6, 9, 23, 30))
        try r.db.writer.write { try auto.insert($0) }
        let gone = try insertSession(r, user: p.user, category: p.study, start: t(2026, 6, 8, 9), end: t(2026, 6, 8, 10))
        try SessionEditor(database: r.db, clock: r.clock).delete(userId: p.user.id, sessionId: gone.id)
        let rick = try seedProfile(r, name: "Rick")
        try insertSession(r, user: rick.user, category: rick.study, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 10))
        r.clock.set(t(2026, 6, 10, 19, 15))
        let running = try timer.start(userId: p.user.id, StartRequest(categoryId: p.study.id))
        r.clock.set(t(2026, 6, 10, 20))

        let text = try CSVExporter(database: r.db, clock: r.clock).csv(for: p.user.id, timeZone: tz)
        XCTAssertTrue(text.hasSuffix("\r\n"))
        XCTAssertTrue(text.contains("\r\n"), "CRLF line ends")
        let rows = parseCSV(text)
        XCTAssertEqual(rows[0], CSVExporter.header)
        XCTAssertEqual(rows.count, 4, "header + 3 live sessions of this profile (deleted and Rick's left out)")
        XCTAssertEqual(rows[1], ["2026-06-09", "09:00", "10:25", "85", "1:25:00", "Study", "Calculus", "Lecture",
                                 "Limits, \"epsilon\" proofs\nand more", "stopped", a.id.uuidString])
        XCTAssertEqual(rows[2], ["2026-06-09", "23:30", "2026-06-10 00:00", "30", "0:30:00", "Workout", "", "", "",
                                 "unanswered check-in", auto.id.uuidString])
        XCTAssertEqual(rows[3], ["2026-06-10", "19:15", "", "45", "0:45:00", "Study", "", "", "", "running", running.id.uuidString])
        XCTAssertTrue(rows.allSatisfy { $0.count == CSVExporter.header.count })

        // Cross-check every exported minute against the database.
        let dbMinutes = try r.db.writer.read {
            try Int64.fetchOne($0, sql: "SELECT SUM((COALESCE(end_at, ?) - start_at) / 60) FROM sessions WHERE user_id = ? AND deleted_at IS NULL",
                               arguments: [r.clock.now(), p.user.id.uuidString])
        }
        XCTAssertEqual(rows.dropFirst().compactMap { Int64($0[3]) }.reduce(0, +), dbMinutes)
    }

    func testEscapingFollowsRFC4180() {
        XCTAssertEqual(CSVExporter.escape("plain"), "plain")
        XCTAssertEqual(CSVExporter.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(CSVExporter.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(CSVExporter.escape("two\nlines"), "\"two\nlines\"")
        XCTAssertEqual(CSVExporter.escape("cr\rhere"), "\"cr\rhere\"")
        XCTAssertEqual(CSVExporter.escape(""), "")
    }

    func testFormulasAreDefused() throws {
        for risky in ["=SUM(A1)", "+1", "-2", "@cmd", "\tx"] {
            XCTAssertEqual(CSVExporter.safe(risky), "'" + risky)
        }
        XCTAssertEqual(CSVExporter.safe("normal note"), "normal note")
        XCTAssertEqual(CSVExporter.safe(""), "")
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        let s = try insertSession(r, user: p.user, category: p.study, start: 1_000, end: 2_000)
        try TimerService(database: r.db, clock: r.clock).setNote(userId: p.user.id, sessionId: s.id, note: "=HYPERLINK(\"x\")")
        let rows = parseCSV(try CSVExporter(database: r.db, clock: r.clock).csv(for: p.user.id, timeZone: tz))
        XCTAssertEqual(rows[1][8], "'=HYPERLINK(\"x\")")
    }

    func testEmptyProfileExportsJustTheHeader() throws {
        let r = try makeRepos(now: 10_000)
        let p = try seedProfile(r)
        XCTAssertEqual(try CSVExporter(database: r.db, clock: r.clock).csv(for: p.user.id, timeZone: tz),
                       CSVExporter.header.joined(separator: ",") + "\r\n")
    }

    func testFileNames() {
        XCTAssertEqual(CSVExporter.fileName(for: "Prak", now: t(2026, 12, 18, 9), timeZone: tz), "DayLog-Prak-2026-12-18.csv")
        XCTAssertEqual(CSVExporter.fileName(for: "Rick / Mo", now: t(2026, 12, 18, 9), timeZone: tz), "DayLog-Rick---Mo-2026-12-18.csv")
        XCTAssertEqual(CSVExporter.fileName(for: "///", now: t(2026, 12, 18, 9), timeZone: tz), "DayLog-profile-2026-12-18.csv")
        XCTAssertEqual(CSVExporter.fileName(for: "Zoë", now: t(2026, 12, 18, 0, 10), timeZone: tz), "DayLog-Zoë-2026-12-18.csv",
                       "the date is local to the profile")
    }

    func testLocalTimesFollowTheTimeZoneGiven() throws {
        let r = try makeRepos(now: 1_800_000_000)
        let p = try seedProfile(r)
        try insertSession(r, user: p.user, category: p.study, start: t(2026, 6, 9, 9), end: t(2026, 6, 9, 10))
        let london = parseCSV(try CSVExporter(database: r.db, clock: r.clock).csv(for: p.user.id, timeZone: TimeZone(identifier: "Europe/London")!))
        XCTAssertEqual(Array(london[1][0...2]), ["2026-06-09", "04:30", "05:30"], "09:00 in India is 04:30 in London (summer time)")
    }

    func testCSVReaderHandlesQuotes() {
        XCTAssertEqual(parseCSV("a,\"b,c\",\"d\"\"e\"\r\nx,,z\r\n"), [["a", "b,c", "d\"e"], ["x", "", "z"]])
    }
}
