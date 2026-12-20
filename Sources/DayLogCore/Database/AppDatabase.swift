import Foundation
import GRDB

/// Owns the SQLite connection and runs migrations.
///
/// - Production: `AppDatabase.onDisk(at:)` (a `DatabasePool`, WAL mode).
/// - Tests: `AppDatabase.inMemory()` (a `DatabaseQueue`).
public final class AppDatabase {
    public let writer: any DatabaseWriter

    /// Wraps an existing connection and brings its schema up to date.
    /// Safe to call repeatedly: migrations that already ran are skipped.
    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration(Migrations.v1Identifier) { db in
            try db.execute(sql: Migrations.v1)
        }
        migrator.registerMigration(Migrations.v2Identifier) { db in
            try db.execute(sql: Migrations.v2)
        }
        migrator.registerMigration(Migrations.v3Identifier) { db in
            try db.execute(sql: Migrations.v3)
        }
        migrator.registerMigration(Migrations.v4Identifier) { db in
            try db.execute(sql: Migrations.v4)
        }
        migrator.registerMigration(Migrations.v5Identifier) { db in
            try db.execute(sql: Migrations.v5)
        }
        return migrator
    }

    static func makeConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return config
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(configuration: makeConfiguration()))
    }

    public static func onDisk(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let pool = try DatabasePool(path: url.path, configuration: makeConfiguration())
        return try AppDatabase(pool)
    }

    /// `Application Support/DayLog/daylog.sqlite`
    public static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return support
            .appendingPathComponent("DayLog", isDirectory: true)
            .appendingPathComponent("daylog.sqlite")
    }
}
