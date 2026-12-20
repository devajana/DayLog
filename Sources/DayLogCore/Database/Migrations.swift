import Foundation

/// Raw SQL for each schema migration, applied in order by `AppDatabase`.
///
/// The SQL lives in plain string literals so `scripts/verify_schema.py` can extract it
/// and check every constraint against real SQLite without needing Swift.
public enum Migrations {
    public static let v1Identifier = "v1_core_tables"
    public static let v2Identifier = "v2_unique_user_names"
    public static let v3Identifier = "v3_case_insensitive_category_names"

    /// Every migration, in the order it is applied.
    public static let v4Identifier = "v4_notes_search"
    public static let v5Identifier = "v5_goals"
    public static let allIdentifiers = [v1Identifier, v2Identifier, v3Identifier, v4Identifier, v5Identifier]

    public static let v1 = """
    CREATE TABLE users (
      id          TEXT PRIMARY KEY,
      name        TEXT NOT NULL,
      settings    TEXT NOT NULL DEFAULT '{}',
      created_at  INTEGER NOT NULL,
      updated_at  INTEGER NOT NULL,
      deleted_at  INTEGER
    );

    CREATE TABLE categories (
      id          TEXT PRIMARY KEY,
      user_id     TEXT NOT NULL REFERENCES users(id),
      name        TEXT NOT NULL,
      color       TEXT NOT NULL,
      icon        TEXT,
      sort_order  INTEGER NOT NULL DEFAULT 0,
      archived_at INTEGER,
      created_at  INTEGER NOT NULL,
      updated_at  INTEGER NOT NULL,
      deleted_at  INTEGER
    );

    CREATE UNIQUE INDEX idx_categories_user_name
      ON categories(user_id, name) WHERE deleted_at IS NULL;

    CREATE TABLE subcategories (
      id          TEXT PRIMARY KEY,
      user_id     TEXT NOT NULL REFERENCES users(id),
      category_id TEXT NOT NULL REFERENCES categories(id),
      kind        TEXT NOT NULL CHECK (kind IN ('subject', 'activity')),
      name        TEXT NOT NULL,
      sort_order  INTEGER NOT NULL DEFAULT 0,
      archived_at INTEGER,
      created_at  INTEGER NOT NULL,
      updated_at  INTEGER NOT NULL,
      deleted_at  INTEGER
    );

    CREATE UNIQUE INDEX idx_subcategories_unique
      ON subcategories(user_id, category_id, kind, name) WHERE deleted_at IS NULL;

    CREATE TABLE sessions (
      id                 TEXT PRIMARY KEY,
      user_id            TEXT NOT NULL REFERENCES users(id),
      category_id        TEXT NOT NULL REFERENCES categories(id),
      subject_id         TEXT REFERENCES subcategories(id),
      activity_id        TEXT REFERENCES subcategories(id),
      start_at           INTEGER NOT NULL,
      end_at             INTEGER,
      end_reason         TEXT CHECK (end_reason IN ('manual', 'unanswered_check_in')),
      check_in_interval  INTEGER NOT NULL DEFAULT 1800,
      check_ins_answered INTEGER NOT NULL DEFAULT 0,
      note               TEXT,
      created_at         INTEGER NOT NULL,
      updated_at         INTEGER NOT NULL,
      deleted_at         INTEGER,
      CHECK (end_at IS NULL OR end_at >= start_at),
      CHECK ((end_at IS NULL) = (end_reason IS NULL))
    );

    CREATE UNIQUE INDEX idx_one_running_per_user
      ON sessions(user_id) WHERE end_at IS NULL AND deleted_at IS NULL;

    CREATE INDEX idx_sessions_user_start     ON sessions(user_id, start_at);
    CREATE INDEX idx_sessions_user_cat_start ON sessions(user_id, category_id, start_at);
    CREATE INDEX idx_sessions_user_subject   ON sessions(user_id, subject_id, start_at);
    """

    /// Two live profiles on the same phone may not share a name (case-insensitive, ASCII case folding).
    /// A soft-deleted profile frees its name.
    public static let v2 = """
    CREATE UNIQUE INDEX idx_users_name_unique
      ON users(lower(name)) WHERE deleted_at IS NULL;
    """

    /// Category and sub category names become unique ignoring case (ASCII case folding, like profile names),
    /// so "Study" and "study" cannot coexist for one profile. Archived rows still count; soft-deleted rows do not.
    /// The index names stay the same; only the indexed expression changes.
    public static let v3 = """
    DROP INDEX idx_categories_user_name;
    CREATE UNIQUE INDEX idx_categories_user_name
      ON categories(user_id, lower(name)) WHERE deleted_at IS NULL;

    DROP INDEX idx_subcategories_unique;
    CREATE UNIQUE INDEX idx_subcategories_unique
      ON subcategories(user_id, category_id, kind, lower(name)) WHERE deleted_at IS NULL;
    """

    /// Full-text search over session notes (FTS5, external content: the notes are stored only in `sessions`).
    /// Triggers keep the index in step with every insert, delete and note change; `rebuild` indexes existing notes.
    /// Soft-deleted sessions stay in the index and are filtered out by the search query.
    ///
    /// `sessions` has no INTEGER PRIMARY KEY, so a VACUUM could renumber its rowids. The app never runs VACUUM;
    /// if it ever does, run `SessionSearch.rebuildIndex` right after.
    public static let v4 = """
    CREATE VIRTUAL TABLE sessions_fts USING fts5(
      note, content='sessions', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2'
    );

    CREATE TRIGGER sessions_fts_ai AFTER INSERT ON sessions BEGIN
      INSERT INTO sessions_fts(rowid, note) VALUES (new.rowid, new.note);
    END;
    CREATE TRIGGER sessions_fts_ad AFTER DELETE ON sessions BEGIN
      INSERT INTO sessions_fts(sessions_fts, rowid, note) VALUES ('delete', old.rowid, old.note);
    END;
    CREATE TRIGGER sessions_fts_au AFTER UPDATE OF note ON sessions BEGIN
      INSERT INTO sessions_fts(sessions_fts, rowid, note) VALUES ('delete', old.rowid, old.note);
      INSERT INTO sessions_fts(rowid, note) VALUES (new.rowid, new.note);
    END;

    INSERT INTO sessions_fts(sessions_fts) VALUES ('rebuild');
    """

    /// Goals (weekly, daily or monthly targets in minutes or sessions).
    ///
    /// A goal is a *series* of versions: changing what is measured (category, sub category, metric, target or period)
    /// closes the current version (`effective_to`) and inserts a new one with the same `series_id`, so past periods
    /// keep the target they had. Pausing, archiving and the end date change the current version in place.
    /// At most one current (open, live) version per series.
    public static let v5 = """
    CREATE TABLE goals (
      id                  TEXT PRIMARY KEY,
      series_id           TEXT NOT NULL,
      user_id             TEXT NOT NULL REFERENCES users(id),
      category_id         TEXT NOT NULL REFERENCES categories(id),
      activity_id         TEXT REFERENCES subcategories(id),
      subject_id          TEXT REFERENCES subcategories(id),
      metric              TEXT NOT NULL CHECK (metric IN ('minutes', 'sessions')),
      target              INTEGER NOT NULL CHECK (target > 0),
      period              TEXT NOT NULL CHECK (period IN ('daily', 'weekly', 'monthly')),
      repeats             INTEGER NOT NULL DEFAULT 1 CHECK (repeats IN (0, 1)),
      start_at            INTEGER NOT NULL,
      end_at              INTEGER,
      effective_from      INTEGER NOT NULL,
      effective_to        INTEGER,
      status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'archived')),
      min_session_seconds INTEGER NOT NULL DEFAULT 600 CHECK (min_session_seconds >= 0),
      created_at          INTEGER NOT NULL,
      updated_at          INTEGER NOT NULL,
      deleted_at          INTEGER,
      CHECK (activity_id IS NULL OR subject_id IS NULL),
      CHECK (repeats = 1 OR end_at IS NOT NULL),
      CHECK (end_at IS NULL OR end_at > start_at),
      CHECK (effective_to IS NULL OR effective_to >= effective_from)
    );

    CREATE INDEX idx_goals_user ON goals(user_id, series_id);
    CREATE UNIQUE INDEX idx_goals_current ON goals(series_id) WHERE effective_to IS NULL AND deleted_at IS NULL;
    """
}
