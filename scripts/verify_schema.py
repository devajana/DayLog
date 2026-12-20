#!/usr/bin/env python3
"""Checks the migrations (v1 to v3) against real SQLite, without needing Swift.

It extracts the SQL from Sources/DayLogCore/Database/Migrations.swift (the exact text the app
runs) and exercises every constraint the M1 test gate requires. Run:

    python3 scripts/verify_schema.py
"""
import re
import sqlite3
import sys
import textwrap
import uuid
from pathlib import Path

SOURCE = Path(__file__).resolve().parent.parent / "Sources/DayLogCore/Database/Migrations.swift"


def load_sql(name: str) -> str:
    text = SOURCE.read_text()
    match = re.search(rf'static let {name} = """\n(.*?)\n\s*"""', text, re.S)
    if not match:
        sys.exit(f'Could not find `static let {name} = """` in Migrations.swift')
    return textwrap.dedent(match.group(1))


V1 = load_sql("v1")
V2 = load_sql("v2")
V3 = load_sql("v3")
V4 = load_sql("v4")
V5 = load_sql("v5")


def new_id() -> str:
    return str(uuid.uuid4()).upper()  # GRDB's .uppercaseString strategy


def connect() -> sqlite3.Connection:
    con = sqlite3.connect(":memory:")
    con.execute("PRAGMA foreign_keys = ON")
    con.executescript(V1)
    con.executescript(V2)
    con.executescript(V3)
    con.executescript(V4)
    con.executescript(V5)
    return con


def connect_v1_only() -> sqlite3.Connection:
    con = sqlite3.connect(":memory:")
    con.execute("PRAGMA foreign_keys = ON")
    con.executescript(V1)
    return con


class World:
    """A database with one user and two categories, plus insert helpers."""

    def __init__(self):
        self.con = connect()
        self.user = self.add_user("Prak")
        self.study = self.add_category(self.user, "Study")
        self.workout = self.add_category(self.user, "Workout")

    def add_user(self, name):
        uid = new_id()
        self.con.execute(
            "INSERT INTO users (id, name, created_at, updated_at) VALUES (?, ?, 1, 1)", (uid, name))
        return uid

    def add_category(self, user, name, deleted_at=None):
        cid = new_id()
        self.con.execute(
            "INSERT INTO categories (id, user_id, name, color, created_at, updated_at, deleted_at)"
            " VALUES (?, ?, ?, '#000000', 1, 1, ?)", (cid, user, name, deleted_at))
        return cid

    def add_sub(self, user, category, kind, name, deleted_at=None):
        sid = new_id()
        self.con.execute(
            "INSERT INTO subcategories (id, user_id, category_id, kind, name, created_at, updated_at, deleted_at)"
            " VALUES (?, ?, ?, ?, ?, 1, 1, ?)", (sid, user, category, kind, name, deleted_at))
        return sid

    def add_session(self, user=None, category=None, start=100, end=None, reason=None,
                    subject=None, activity=None, deleted_at=None):
        sid = new_id()
        self.con.execute(
            "INSERT INTO sessions (id, user_id, category_id, subject_id, activity_id, start_at, end_at,"
            " end_reason, created_at, updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, 1, ?)",
            (sid, user or self.user, category or self.study, subject, activity, start, end, reason, deleted_at))
        return sid


results = []


def check_ok(name, fn):
    try:
        fn(World())
        results.append((name, True, ""))
    except Exception as exc:  # noqa: BLE001
        results.append((name, False, f"expected success, got {type(exc).__name__}: {exc}"))


def check_rejected(name, fn):
    try:
        fn(World())
    except sqlite3.IntegrityError:
        results.append((name, True, ""))
    except Exception as exc:  # noqa: BLE001
        results.append((name, False, f"expected IntegrityError, got {type(exc).__name__}: {exc}"))
    else:
        results.append((name, False, "expected the database to reject this, but it was accepted"))


# ---- schema shape -------------------------------------------------------------------------------

def schema_shape(w):
    tables = {r[0] for r in w.con.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    assert {"users", "categories", "subcategories", "sessions", "goals"} <= tables, tables
    indexes = {r[0] for r in w.con.execute(
        "SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'idx_%'")}
    assert indexes == {
        "idx_categories_user_name", "idx_subcategories_unique", "idx_one_running_per_user",
        "idx_sessions_user_start", "idx_sessions_user_cat_start", "idx_sessions_user_subject",
        "idx_users_name_unique", "idx_goals_user", "idx_goals_current",
    }, indexes
    cols = {r[1] for r in w.con.execute("PRAGMA table_info(sessions)")}
    assert {"end_reason", "check_in_interval", "check_ins_answered", "subject_id", "activity_id"} <= cols
    assert "last_confirmed_at" not in cols


check_ok("schema has all tables, indexes and check-in columns", schema_shape)


def defaults(w):
    sid = w.add_session()
    row = w.con.execute(
        "SELECT check_in_interval, check_ins_answered FROM sessions WHERE id = ?", (sid,)).fetchone()
    assert row == (1800, 0), row
    settings = w.con.execute("SELECT settings FROM users WHERE id = ?", (w.user,)).fetchone()[0]
    assert settings == "{}", settings


check_ok("defaults: check-in interval 1800, answered 0, user settings '{}'", defaults)

# ---- session time rules -------------------------------------------------------------------------

check_rejected("end before start is rejected",
               lambda w: w.add_session(start=200, end=100, reason="manual"))
check_ok("end equal to start is allowed",
         lambda w: w.add_session(start=200, end=200, reason="manual"))
check_rejected("end_reason set while running is rejected",
               lambda w: w.add_session(start=200, end=None, reason="manual"))
check_rejected("ended session without end_reason is rejected",
               lambda w: w.add_session(start=200, end=300, reason=None))
check_ok("both valid end reasons are accepted",
         lambda w: (w.add_session(start=100, end=200, reason="manual"),
                    w.add_session(start=300, end=400, reason="unanswered_check_in")))
check_rejected("unknown end_reason value is rejected",
               lambda w: w.add_session(start=100, end=200, reason="bogus"))

# ---- one running session per user ---------------------------------------------------------------

check_rejected("second running session for the same user is rejected",
               lambda w: (w.add_session(category=w.study), w.add_session(category=w.workout, start=200)))


def two_users_running(w):
    other = w.add_user("Second")
    other_cat = w.add_category(other, "Study")
    w.add_session()
    w.add_session(user=other, category=other_cat)


check_ok("running sessions for different users are allowed", two_users_running)
check_ok("an ended session does not block a new running session",
         lambda w: (w.add_session(start=100, end=200, reason="manual"), w.add_session(start=300)))
check_ok("a soft-deleted running session does not block a new one",
         lambda w: (w.add_session(deleted_at=250), w.add_session(category=w.workout, start=300)))


def stop_then_start(w):
    sid = w.add_session()
    w.con.execute("UPDATE sessions SET end_at = 200, end_reason = 'manual' WHERE id = ?", (sid,))
    w.add_session(category=w.workout, start=200)


check_ok("stopping the running session allows starting another", stop_then_start)

# ---- category names -----------------------------------------------------------------------------

check_rejected("duplicate category name for the same user is rejected",
               lambda w: w.add_category(w.user, "Study"))


def same_name_other_user(w):
    other = w.add_user("Second")
    w.add_category(other, "Study")


check_ok("same category name for different users is allowed", same_name_other_user)


def name_reuse_after_delete(w):
    w.con.execute("UPDATE categories SET deleted_at = 5 WHERE id = ?", (w.study,))
    w.add_category(w.user, "Study")


check_ok("category name can be reused after soft delete", name_reuse_after_delete)

# ---- sub categories -----------------------------------------------------------------------------

check_rejected("duplicate subcategory is rejected",
               lambda w: (w.add_sub(w.user, w.workout, "activity", "Run"),
                          w.add_sub(w.user, w.workout, "activity", "Run")))
check_ok("same name with a different kind is allowed",
         lambda w: (w.add_sub(w.user, w.study, "subject", "Test"),
                    w.add_sub(w.user, w.study, "activity", "Test")))
check_ok("same subcategory name in different categories is allowed",
         lambda w: (w.add_sub(w.user, w.study, "activity", "Walk"),
                    w.add_sub(w.user, w.workout, "activity", "Walk")))
check_ok("subcategory name can be reused after soft delete",
         lambda w: (w.add_sub(w.user, w.study, "subject", "Calculus", deleted_at=8),
                    w.add_sub(w.user, w.study, "subject", "Calculus")))
check_rejected("invalid subcategory kind is rejected",
               lambda w: w.add_sub(w.user, w.study, "bogus", "X"))

# ---- foreign keys -------------------------------------------------------------------------------

check_rejected("category with unknown user is rejected", lambda w: w.add_category(new_id(), "Orphan"))
check_rejected("subcategory with unknown category is rejected",
               lambda w: w.add_sub(w.user, new_id(), "activity", "X"))
check_rejected("session with unknown category is rejected", lambda w: w.add_session(category=new_id()))
check_rejected("session with unknown user is rejected", lambda w: w.add_session(user=new_id()))
check_rejected("session with unknown subject is rejected", lambda w: w.add_session(subject=new_id()))
check_rejected("session with unknown activity is rejected", lambda w: w.add_session(activity=new_id()))


def valid_subs(w):
    subject = w.add_sub(w.user, w.study, "subject", "Calculus")
    activity = w.add_sub(w.user, w.study, "activity", "Lecture")
    w.add_session(subject=subject, activity=activity)


check_ok("session with valid subject and activity is accepted", valid_subs)


def fk_on(w):
    assert w.con.execute("PRAGMA foreign_keys").fetchone()[0] == 1


check_ok("foreign keys pragma is on", fk_on)

# ---- required values and queries ----------------------------------------------------------------


def missing_color(w):
    w.con.execute("INSERT INTO categories (id, user_id, name, created_at, updated_at)"
                  " VALUES (?, ?, 'NoColor', 1, 1)", (new_id(), w.user))


check_rejected("missing required column (category color) is rejected", missing_color)


def rollback(w):
    try:
        with w.con:  # transaction
            w.add_session(start=1, end=2, reason="manual")
            w.add_session(start=5, end=3, reason="manual")  # violates CHECK
    except sqlite3.IntegrityError:
        pass
    count = w.con.execute("SELECT COUNT(*) FROM sessions").fetchone()[0]
    assert count == 0, count


check_ok("failed insert inside a transaction rolls everything back", rollback)


def day_totals(w):
    """The documented totals query clamps sessions to the day, so midnight needs no splitting."""
    day_start, day_end, now = 86_400, 172_800, 200_000
    w.add_session(category=w.study, start=80_000, end=90_000, reason="manual")          # crosses start
    w.add_session(category=w.study, start=100_000, end=103_600, reason="manual")        # inside
    w.add_session(category=w.workout, start=170_000, end=180_000, reason="manual")      # crosses end
    w.add_session(category=w.workout, start=200, end=300, reason="manual")              # other day
    w.add_session(category=w.workout, start=175_000, deleted_at=1)                      # deleted, running
    rows = dict(w.con.execute(
        """
        SELECT category_id,
               SUM(MIN(COALESCE(end_at, :now), :dayEnd) - MAX(start_at, :dayStart)) AS seconds
        FROM sessions
        WHERE user_id = :uid AND deleted_at IS NULL
          AND start_at < :dayEnd AND COALESCE(end_at, :now) > :dayStart
        GROUP BY category_id
        """,
        {"now": now, "dayStart": day_start, "dayEnd": day_end, "uid": w.user}).fetchall())
    assert rows[w.study] == (90_000 - 86_400) + 3_600, rows
    assert rows[w.workout] == 172_800 - 170_000, rows


check_ok("totals query clamps midnight-crossing sessions and ignores deleted rows", day_totals)

# ---- profile names (migration v2) ---------------------------------------------------------------

check_rejected("duplicate profile name is rejected", lambda w: w.add_user("Prak"))
check_rejected("duplicate profile name is rejected ignoring case", lambda w: w.add_user("PRAK"))
check_ok("a different profile name is allowed", lambda w: w.add_user("Prakruthi"))


def user_name_reuse(w):
    w.con.execute("UPDATE users SET deleted_at = 5 WHERE id = ?", (w.user,))
    w.add_user("Prak")


check_ok("a soft-deleted profile frees its name", user_name_reuse)
check_ok("case folding is ASCII only (known limit): Émile and émile coexist",
         lambda w: (w.add_user("Émile"), w.add_user("émile")))


def upgrade_keeps_data(_unused):
    con = connect_v1_only()
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U2', 'Prak', 2, 2)")  # v1 allowed this
    con.execute("DELETE FROM users WHERE id = 'U2'")
    con.executescript(V2)
    assert con.execute("SELECT COUNT(*) FROM users").fetchone()[0] == 1


check_ok("v1 database upgrades to v2 and keeps its data", upgrade_keeps_data)


def upgrade_with_duplicates(_unused):
    con = connect_v1_only()
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U2', 'prak', 2, 2)")
    con.executescript(V2)   # must fail: duplicates already exist


check_rejected("upgrading a v1 database that already has duplicate names fails", upgrade_with_duplicates)

# ---- category and sub category names (migration v3) ---------------------------------------------

check_rejected("duplicate category name is rejected ignoring case", lambda w: w.add_category(w.user, "STUDY"))
check_ok("same category name for another profile is allowed",
         lambda w: w.add_category(w.add_user("Anu"), "Study"))
check_ok("a soft-deleted category frees its name ignoring case",
         lambda w: (w.con.execute("UPDATE categories SET deleted_at = 5 WHERE id = ?", (w.workout,)),
                    w.add_category(w.user, "WORKOUT")))


def archived_category_keeps_name(w):
    w.con.execute("UPDATE categories SET archived_at = 5 WHERE id = ?", (w.workout,))
    w.add_category(w.user, "workout")


check_rejected("an archived category keeps its name", archived_category_keeps_name)
check_rejected("duplicate sub category name is rejected ignoring case",
               lambda w: (w.add_sub(w.user, w.workout, "activity", "Run"), w.add_sub(w.user, w.workout, "activity", "run")))
check_ok("same sub category name as the other kind or in another category is allowed",
         lambda w: (w.add_sub(w.user, w.study, "activity", "Run"), w.add_sub(w.user, w.study, "subject", "Run"),
                    w.add_sub(w.user, w.workout, "activity", "Run")))


def connect_v2_only():
    con = connect_v1_only()
    con.executescript(V2)
    return con


def v3_upgrade_keeps_data(_unused):
    con = connect_v2_only()
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.execute("INSERT INTO categories (id, user_id, name, color, created_at, updated_at) VALUES ('C1', 'U1', 'Study', '#000000', 1, 1)")
    con.executescript(V3)
    assert con.execute("SELECT COUNT(*) FROM categories").fetchone()[0] == 1


check_ok("v2 database upgrades to v3 and keeps its data", v3_upgrade_keeps_data)


def v3_upgrade_with_case_duplicates(_unused):
    con = connect_v2_only()
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.execute("INSERT INTO categories (id, user_id, name, color, created_at, updated_at) VALUES ('C1', 'U1', 'Study', '#000000', 1, 1)")
    con.execute("INSERT INTO categories (id, user_id, name, color, created_at, updated_at) VALUES ('C2', 'U1', 'study', '#000000', 1, 1)")
    con.executescript(V3)   # must fail


check_rejected("upgrading to v3 with case-only duplicate categories fails", v3_upgrade_with_case_duplicates)

# ---- v4: notes search -----------------------------------------------------------------------------

def fts_ids(con, q):
    return [r[0] for r in con.execute(
        "SELECT s.id FROM sessions s JOIN sessions_fts f ON f.rowid = s.rowid "
        "WHERE sessions_fts MATCH ? AND s.deleted_at IS NULL ORDER BY s.start_at", (q,))]


def fts_follows_writes(w):
    sid = w.add_session(start=100, end=200, reason="manual")
    w.con.execute("UPDATE sessions SET note = 'Calculus limits' WHERE id = ?", (sid,))
    assert fts_ids(w.con, '"calc"*') == [sid], "insert/update not indexed"
    w.con.execute("UPDATE sessions SET note = 'Physics' WHERE id = ?", (sid,))
    assert fts_ids(w.con, '"calc"*') == [] and fts_ids(w.con, '"phys"*') == [sid], "old words left behind"
    w.con.execute("UPDATE sessions SET start_at = 50 WHERE id = ?", (sid,))
    assert len(w.con.execute("SELECT rowid FROM sessions_fts WHERE sessions_fts MATCH 'physics'").fetchall()) == 1
    w.con.execute("UPDATE sessions SET deleted_at = 5 WHERE id = ?", (sid,))
    assert fts_ids(w.con, '"phys"*') == [], "soft-deleted row found"
    w.con.execute("DELETE FROM sessions WHERE id = ?", (sid,))
    w.con.execute("INSERT INTO sessions_fts(sessions_fts) VALUES ('integrity-check')")


check_ok("v4 notes index follows insert, update, soft and hard delete", fts_follows_writes)


def fts_accents(w):
    sid = w.add_session(start=100, end=200, reason="manual")
    w.con.execute("UPDATE sessions SET note = 'Café run' WHERE id = ?", (sid,))
    assert fts_ids(w.con, '"cafe"*') == [sid]


check_ok("v4 search ignores accents", fts_accents)


def v4_upgrade_backfills(_unused):
    con = connect_v2_only()
    con.executescript(V3)
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.execute("INSERT INTO categories (id, user_id, name, color, created_at, updated_at) VALUES ('C1', 'U1', 'Study', '#000000', 1, 1)")
    con.execute("INSERT INTO sessions (id, user_id, category_id, start_at, end_at, end_reason, note, created_at, updated_at)"
                " VALUES ('S1', 'U1', 'C1', 1, 2, 'manual', 'old note', 1, 1)")
    con.executescript(V4)
    assert fts_ids(con, '"old"*') == ["S1"], "existing notes not indexed"


check_ok("v3 database upgrades to v4 and existing notes are searchable", v4_upgrade_backfills)

# ---- v5: goals --------------------------------------------------------------------------------------

def add_goal(w, series=None, effective_from=100, effective_to=None, deleted_at=None, **overrides):
    gid = new_id()
    row = dict(id=gid, series_id=series or gid, user_id=w.user, category_id=w.study, activity_id=None,
               subject_id=None, metric="minutes", target=600, period="weekly", repeats=1, start_at=100,
               end_at=None, effective_from=effective_from, effective_to=effective_to, status="active",
               created_at=1, updated_at=1, deleted_at=deleted_at)
    row.update(overrides)
    cols = ", ".join(row)
    w.con.execute(f"INSERT INTO goals ({cols}) VALUES ({', '.join('?' * len(row))})", tuple(row.values()))
    return gid


def goal_defaults(w):
    gid = add_goal(w)
    status, minimum = w.con.execute("SELECT status, min_session_seconds FROM goals WHERE id = ?", (gid,)).fetchone()
    assert (status, minimum) == ("active", 600), (status, minimum)


check_ok("v5 goal defaults: active, 10-minute minimum session", goal_defaults)
check_ok("v5 one-off goal with an end is accepted", lambda w: add_goal(w, repeats=0, end_at=200))
check_rejected("v5 rejects a one-off goal without an end", lambda w: add_goal(w, repeats=0))
check_rejected("v5 rejects an end before the start", lambda w: add_goal(w, repeats=0, end_at=100))
check_rejected("v5 rejects target 0", lambda w: add_goal(w, target=0))
check_rejected("v5 rejects an unknown metric", lambda w: add_goal(w, metric="hours"))
check_rejected("v5 rejects an unknown period", lambda w: add_goal(w, period="yearly"))
check_rejected("v5 rejects an unknown status", lambda w: add_goal(w, status="done"))
check_rejected("v5 rejects repeats other than 0/1", lambda w: add_goal(w, repeats=2))
check_rejected("v5 rejects a negative minimum session", lambda w: add_goal(w, min_session_seconds=-1))
check_rejected("v5 rejects effective_to before effective_from", lambda w: add_goal(w, effective_from=200, effective_to=150))
check_rejected("v5 rejects both an activity and a subject", lambda w: add_goal(
    w, activity_id=w.add_sub(w.user, w.study, "activity", "Lecture"),
    subject_id=w.add_sub(w.user, w.study, "subject", "Math")))
check_rejected("v5 rejects a goal on a missing category", lambda w: add_goal(w, category_id=new_id()))
check_rejected("v5 rejects a goal for a missing user", lambda w: add_goal(w, user_id=new_id()))


def goal_versions(w):
    first = add_goal(w, effective_from=100, effective_to=200)
    add_goal(w, series=first, effective_from=200)
    add_goal(w, series=first, effective_from=300, deleted_at=400)  # deleted: doesn't count as current


check_ok("v5 one closed and one current version per goal", goal_versions)


def two_current_versions(w):
    first = add_goal(w)
    add_goal(w, series=first, effective_from=200)


check_rejected("v5 rejects two current versions of one goal", two_current_versions)


def v5_upgrade_keeps_data(_unused):
    con = connect_v2_only()
    con.executescript(V3)
    con.executescript(V4)
    con.execute("INSERT INTO users (id, name, created_at, updated_at) VALUES ('U1', 'Prak', 1, 1)")
    con.executescript(V5)
    assert con.execute("SELECT COUNT(*) FROM users").fetchone()[0] == 1
    assert con.execute("SELECT COUNT(*) FROM goals").fetchone()[0] == 0


check_ok("v4 database upgrades to v5 and keeps its data", v5_upgrade_keeps_data)

# ---- report -------------------------------------------------------------------------------------

failed = [r for r in results if not r[1]]
width = max(len(r[0]) for r in results)
for name, ok, detail in results:
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"\n      {detail}" if detail else ""))
print(f"\n{len(results) - len(failed)}/{len(results)} checks passed (SQLite {sqlite3.sqlite_version})")
sys.exit(1 if failed else 0)
