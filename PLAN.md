# DayLog: Implementation Plan (v11)

An offline-first iOS time logger. Users start and stop timed sessions for categories (initially **Study** and **Workout**), pick a sub category when they start, add optional notes when they stop, get a check-in notification every 30 minutes while a timer runs, and see daily totals and history. Two users, data stored on-device, built to grow (sync backend and extension come much later).

> **2026-12-21 (v11): DayLog also runs as a website.** Installing the iOS build didn't work out, so Prak asked for a
> website on the cheapest hosting. The web version lives in `web/` (TypeScript, Preact, IndexedDB), follows the same
> rules as the iOS core, and is hosted for free on GitHub Pages. It installs on the iPhone Home Screen and works offline.
> See milestone M10 and decisions 36 to 41. The Swift code stays as it is.

**Working rule:** no milestone is "done" until its test gate (section 8) passes. We do not start the next milestone before that.

## 1. Decisions

| Area | Choice |
|---|---|
| Platform | iOS only (iOS 17+) |
| Language / UI | Swift + SwiftUI |
| Database | SQLite via [GRDB](https://github.com/groue/GRDB.swift) |
| Architecture | MVVM + repository layer |
| Connectivity | Fully offline for now |
| Users | Multiple local profiles; every row is scoped by `user_id` |
| IDs | UUIDs (text), so a future server sync needs no re-keying |
| Time | UTC epoch seconds stored; local-day boundaries (midnight) computed in Swift |
| Start while running | Ask for confirmation, then stop the old session and start the new one |
| Forgotten timers | Session ends at the first unanswered check-in |
| Reminders | Local notifications (`UserNotifications`), no server needed |
| Testing | XCTest / Swift Testing for logic, XCUITest for flows, manual device checklist per milestone |

## 2. Product behavior

### Starting a session
1. User taps a category (Study or Workout).
2. A sheet asks for sub categories, then **Start**:
   - **Study:** *Subject* (user-defined, e.g. Calculus, Physics) and *Activity* (Lecture, Self-study, Test).
   - **Workout:** *Activity* (Walk, Run, Strength training).
3. Selection is optional but fast: the sheet pre-selects the user's last choices for that category, and there is a one-tap "Start without details".
4. The start time is recorded when **Start** is tapped.
5. If a session is already running, the app asks first: "Stop *Study: Calculus* (running 45m) and start *Workout: Run*?" with **Stop and start** / **Cancel**. Cancel leaves the running session untouched. Confirming ends the old session at the moment of the tap and starts the new one in a single transaction.

### While running
- The timer screen shows the category, sub categories, and live elapsed time (derived from `start_at`).
- Every 30 minutes a notification asks "Still studying?" with **Still going** and **Stop** buttons (details in section 6).
- If a check-in goes unanswered, the session ends at that check-in's time (see "Unanswered check-ins" in section 6). The next time the user opens the app, they see: "Your Study session ended at 3:00 PM because a check-in wasn't answered." with **Edit end time** and **Add note**.

### Stopping a session
1. User taps **Stop**; the end time is recorded immediately, at the tap.
2. A sheet then offers an optional note ("Add a note, or skip"). Skipping saves the session unchanged. The note can also be added or edited later from Session Detail.

### End of day
Today screen shows total time per category (and a breakdown by subject / activity), plus the session list with notes.

## 3. Project structure

> **As built:** the code lives in a Swift package (`DayLogCore`) plus a thin SwiftUI app target (`DayLogApp`), rather than folders inside one app target. See `README.md` in the package for the real layout; the tree below is the original intent.

```
DayLog/
  DayLogApp.swift                 # app entry, builds AppEnvironment
  App/
    AppEnvironment.swift          # database, repositories, services (dependency container)
    RootView.swift                # user picker vs. main tab view
    CurrentUserStore.swift        # remembers the active user id
    NotificationDelegate.swift    # handles notification actions (Still going / Stop)
  Core/
    Database/
      AppDatabase.swift           # DatabasePool setup, file location
      Migrations.swift            # all schema migrations, in order
    Models/
      User.swift
      Category.swift
      Subcategory.swift
      Session.swift
    Repositories/
      UserRepository.swift
      CategoryRepository.swift    # categories and subcategories
      SessionRepository.swift     # CRUD, running-session lookup, range queries, search
    Services/
      Clock.swift                 # protocol so tests can control "now"
      TimerService.swift          # start / stop / switch / check-in answers / reconcile
      ReminderService.swift       # schedules and cancels check-in notifications
      SummaryService.swift        # per-day and per-range totals
  Features/
    UserPicker/
    Timer/                        # start sheet, switch confirmation, running view, stop-note sheet
    Today/                        # totals per category + session list
    History/                      # day/week browsing, notes search
    SessionDetail/                # edit times, category, sub categories, note; delete
    Settings/                     # categories, subcategories, reminders, week start
  Shared/
    UI/
    Extensions/
DayLogTests/                      # unit + integration
DayLogUITests/                    # XCUITest flows
```

## 4. Schema

### Migration v1: core tables

```sql
CREATE TABLE users (
  id          TEXT PRIMARY KEY,
  name        TEXT NOT NULL,
  settings    TEXT NOT NULL DEFAULT '{}',   -- JSON: timezone, week start, reminder interval, etc.
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  deleted_at  INTEGER
);

CREATE TABLE categories (
  id          TEXT PRIMARY KEY,
  user_id     TEXT NOT NULL REFERENCES users(id),
  name        TEXT NOT NULL,
  color       TEXT NOT NULL,                -- hex, e.g. "#4F46E5"
  icon        TEXT,                         -- SF Symbol name
  sort_order  INTEGER NOT NULL DEFAULT 0,
  archived_at INTEGER,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  deleted_at  INTEGER
);

CREATE UNIQUE INDEX idx_categories_user_name
  ON categories(user_id, name) WHERE deleted_at IS NULL;

-- Sub categories belong to a category and have a kind.
-- Study:   kind 'subject' (user-defined) and 'activity' (Lecture, Self-study, Test)
-- Workout: kind 'activity' (Walk, Run, Strength training)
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
  subject_id         TEXT REFERENCES subcategories(id),  -- optional
  activity_id        TEXT REFERENCES subcategories(id),  -- optional
  start_at           INTEGER NOT NULL,                   -- UTC epoch seconds
  end_at             INTEGER,                            -- NULL while running
  end_reason         TEXT CHECK (end_reason IN ('manual', 'unanswered_check_in')),
  check_in_interval  INTEGER NOT NULL DEFAULT 1800,      -- seconds between check-ins
  check_ins_answered INTEGER NOT NULL DEFAULT 0,         -- how many check-ins were answered
  note               TEXT,
  created_at         INTEGER NOT NULL,
  updated_at         INTEGER NOT NULL,
  deleted_at         INTEGER,
  CHECK (end_at IS NULL OR end_at >= start_at),
  CHECK ((end_at IS NULL) = (end_reason IS NULL))        -- running <=> no end reason
);

-- Enforces at most one running session per user, at the database level
CREATE UNIQUE INDEX idx_one_running_per_user
  ON sessions(user_id) WHERE end_at IS NULL AND deleted_at IS NULL;

CREATE INDEX idx_sessions_user_start     ON sessions(user_id, start_at);
CREATE INDEX idx_sessions_user_cat_start ON sessions(user_id, category_id, start_at);
CREATE INDEX idx_sessions_user_subject   ON sessions(user_id, subject_id, start_at);
```

### Migration v2: unique profile names (built in M2)

```sql
CREATE UNIQUE INDEX idx_users_name_unique
  ON users(lower(name)) WHERE deleted_at IS NULL;
```

Profile names are trimmed, 1 to 40 characters, and unique among live profiles (case-insensitive for A to Z only). A deleted profile frees its name.

### Migration v3: case-insensitive category names (built in M3)

```sql
DROP INDEX idx_categories_user_name;
CREATE UNIQUE INDEX idx_categories_user_name
  ON categories(user_id, lower(name)) WHERE deleted_at IS NULL;
DROP INDEX idx_subcategories_unique;
CREATE UNIQUE INDEX idx_subcategories_unique
  ON subcategories(user_id, category_id, kind, lower(name)) WHERE deleted_at IS NULL;
```

Category, subject and activity names follow the profile-name rules: trimmed, 1 to 40 characters, unique ignoring A to Z case. Archived items keep their names; deleted ones free them.

### Migration v4: notes search (built in M7)

```sql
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

INSERT INTO sessions_fts(sessions_fts) VALUES ('rebuild');  -- indexes notes written before v4
```

- Search ignores case and accents ("cafe" finds "Café") and matches word starts ("calc" finds "Calculus"). Every word typed must match; punctuation and FTS operators (AND, OR, NOT, quotes, `*`) are treated as plain text.
- Soft-deleted sessions stay in the index and are filtered out by the search query, so Undo needs no index work.
- `sessions` has no INTEGER PRIMARY KEY, so a `VACUUM` could renumber rowids. The app never vacuums; if it ever does, call `SessionEditor.rebuildSearchIndex()` right after.

### Migration v5: goals (built in M8.2)

```sql
CREATE TABLE goals (
  id                  TEXT PRIMARY KEY,
  series_id           TEXT NOT NULL,          -- every version of one goal shares it
  user_id             TEXT NOT NULL REFERENCES users(id),
  category_id         TEXT NOT NULL REFERENCES categories(id),
  activity_id         TEXT REFERENCES subcategories(id),
  subject_id          TEXT REFERENCES subcategories(id),
  metric              TEXT NOT NULL CHECK (metric IN ('minutes', 'sessions')),
  target              INTEGER NOT NULL CHECK (target > 0),   -- minutes, or a count of sessions
  period              TEXT NOT NULL CHECK (period IN ('daily', 'weekly', 'monthly')),
  repeats             INTEGER NOT NULL DEFAULT 1 CHECK (repeats IN (0, 1)),
  start_at            INTEGER NOT NULL,       -- start of the first period
  end_at              INTEGER,                -- one-off goals only (exclusive)
  effective_from      INTEGER NOT NULL,
  effective_to        INTEGER,                -- NULL = the current version
  status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'archived')),
  min_session_seconds INTEGER NOT NULL DEFAULT 600 CHECK (min_session_seconds >= 0),
  created_at, updated_at, deleted_at,
  CHECK (activity_id IS NULL OR subject_id IS NULL),
  CHECK (repeats = 1 OR end_at IS NOT NULL),
  CHECK (end_at IS NULL OR end_at > start_at),
  CHECK (effective_to IS NULL OR effective_to >= effective_from)
);
CREATE INDEX idx_goals_user ON goals(user_id, series_id);
CREATE UNIQUE INDEX idx_goals_current ON goals(series_id) WHERE effective_to IS NULL AND deleted_at IS NULL;
```

- Changing what a goal measures (category, sub-category, metric, target or period) closes the current version and adds a new one from now, so past periods keep the target they had. Pause, archive, "Renew" and the end date edit the current version in place.
- Deleting a goal soft-deletes every version. Deleting a profile, a category or a sub-category soft-deletes the goals on it.

### Seed data (when a user profile is created)

- Categories: **Study** (`book.fill`), **Workout** (`figure.run`)
- Study activities: Lecture, Self-study, Test
- Workout activities: Walk, Run, Strength training
- Study subjects: none by default; the user adds them (first-run prompt: "Add your first subject")

### Design notes

- **Soft deletes:** set `deleted_at` instead of removing rows. Every read query filters `deleted_at IS NULL`.
- **Always bump `updated_at`** on any change. Sync will rely on it later.
- **Duration is never stored.** It is `end_at - start_at`, or `now - start_at` for the running session.
- **Archiving a subcategory** hides it from the start sheet but keeps history intact.
- **Per-user experience:** each user has their own categories, subcategories, and settings.
- **New tracked activity** is a new `categories` row plus its subcategories. No schema change.
- **Check-in state lives on the session** (`check_in_interval`, `check_ins_answered`). The due time of any check-in is pure arithmetic: check-in *n* is due at `start_at + n * check_in_interval`. That makes the "first unanswered check-in" rule a deterministic function of stored data, easy to test and safe to recompute after a crash or reboot.
- **`end_reason`** lets the UI explain why a session ended and lets History flag auto-ended sessions.

## 5. Swift model sketch

```swift
import GRDB

enum EndReason: String, Codable { case manual, unansweredCheckIn = "unanswered_check_in" }

struct Session: Codable, FetchableRecord, PersistableRecord, Identifiable {
    var id: UUID
    var userId: UUID
    var categoryId: UUID
    var subjectId: UUID?
    var activityId: UUID?
    var startAt: Int64          // epoch seconds, UTC
    var endAt: Int64?
    var endReason: EndReason?
    var checkInInterval: Int64  // seconds, default 1800
    var checkInsAnswered: Int
    var note: String?
    var createdAt: Int64
    var updatedAt: Int64
    var deletedAt: Int64?

    static let databaseTableName = "sessions"
    // GRDB 7: this hook must be a *method*. Declared as a property it compiles but is silently ignored
    // and UUIDs are stored as 16-byte blobs (found by the M1 tests).
    static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy { .uppercaseString }
    // Column names are mapped with explicit CodingKeys (check_in_interval, ...), not a global strategy.

    var isRunning: Bool { endAt == nil }
    func duration(now: Int64) -> Int64 { (endAt ?? now) - startAt }

    /// Due time of the next check-in the user still owes an answer to.
    var nextCheckInAt: Int64 { startAt + Int64(checkInsAnswered + 1) * checkInInterval }
}
```

`User`, `Category`, and `Subcategory` follow the same pattern.

## 6. Services

```swift
protocol SessionRepository {
    func runningSession(for user: UUID) throws -> Session?
    func sessions(for user: UUID, from: Int64, to: Int64) throws -> [Session]
    func insert(_ s: Session) throws
    func update(_ s: Session) throws
    func softDelete(id: UUID, at now: Int64) throws
    func search(user: UUID, query: String) throws -> [Session]      // v2 / FTS
}

enum TimerError: Error { case sessionAlreadyRunning(Session) }

struct ReconcileResult { let endedSession: Session? }              // non-nil if auto-ended

protocol TimerService {
    func start(user: UUID, category: UUID, subject: UUID?, activity: UUID?) throws -> Session
        // throws .sessionAlreadyRunning(current) so the UI can show the confirmation
    func stopAndStart(user: UUID, category: UUID, subject: UUID?, activity: UUID?) throws -> Session
        // one transaction: old ends at now (reason manual), new starts at now
    func stop(user: UUID) throws -> Session                         // end_at = now, reason manual
    func setNote(sessionId: UUID, note: String?) throws             // used by the stop sheet
    func answerCheckIn(user: UUID) throws                           // check_ins_answered += 1
    func reconcile(user: UUID) throws -> ReconcileResult            // applies the unanswered rule
}

protocol ReminderService {
    func requestAuthorizationIfNeeded() async -> Bool
    func scheduleNextCheckIn(for session: Session, subjectName: String?, categoryName: String)
    func cancelCheckIns(sessionId: UUID)
}
```

**Timer rules**
- A running timer is recovered on launch from `runningSession(for:)`. Never hold the timer only in memory.
- The elapsed display derives from `start_at`, so it stays correct while backgrounded.
- The stop sheet's note is saved as an update to the already-ended session. Dismissing the sheet never loses the session.
- `stopAndStart` is atomic: if starting the new session fails, the old one stays running.

**Check-in notifications (every 30 minutes)**
- Check-in *n* is due at `start_at + n * check_in_interval` (the interval defaults to 30 minutes and is stored on the session, so changing the setting later never rewrites past sessions).
- iOS cannot run a timer in the background, so only **one check-in is scheduled at a time**, as a local notification for the next due time. Starting a session schedules check-in 1.
- Each notification has a category with two actions:
  - **Still going** (works from the lock screen without opening the app): calls `answerCheckIn` and schedules the next check-in.
  - **Stop**: calls `stop`, ending the session at the moment of the tap, and cancels anything pending. The user can fix the end time later in Session Detail.
- Tapping the notification body, or opening the app while the check-in is still within its response window, counts as answering it and lands on the running timer.
- Notification text includes context, e.g. "Still studying Calculus? 1h 30m so far."
- Notification permission is requested the first time a timer starts, with a short explanation first. If denied, the app keeps working, there are simply no check-ins (so no auto-end), and Settings shows a hint.
- Relaunching the app reconciles first, then ensures exactly one check-in is pending for a running session (it reschedules if the system dropped it).

**Unanswered check-ins (decided: the session ends at the first unanswered check-in)**
- The *response window* for a check-in is one interval (30 minutes) after its due time *T*.
- `reconcile` runs on app launch, on foreground, before every summary or history read, and when a notification response launches the app. For a running session:
  - Let `T = nextCheckInAt`. If `now > T + interval`, the check-in went unanswered, so set `end_at = T` and `end_reason = 'unanswered_check_in'`.
  - If `T <= now <= T + interval` and the user is opening the app, that counts as answering (`check_ins_answered += 1`, schedule the next one).
  - If `now < T`, nothing happens.
- Because only one check-in is ever scheduled, an ignored check-in produces no follow-up notification spam.
- The result is surfaced once with a banner ("ended at 3:00 PM because a check-in wasn't answered") offering **Edit end time** and **Add note**.
- Trade-off to be aware of: the end time is the check-in's due time, so a session can include up to 30 minutes after the user's last real confirmation. That is why editing the end time is one tap away.

## 7. Key queries

All summary reads call `reconcile` first, so an abandoned timer is never counted past its first unanswered check-in.

### Totals per category for a local day

The app converts the user's local day to `[dayStart, dayEnd)` in epoch seconds and passes those in. Clamping handles sessions that cross midnight, so no splitting is needed.

```sql
SELECT category_id,
       SUM(MIN(COALESCE(end_at, :now), :dayEnd) - MAX(start_at, :dayStart)) AS seconds
FROM sessions
WHERE user_id = :uid
  AND deleted_at IS NULL
  AND start_at < :dayEnd
  AND COALESCE(end_at, :now) > :dayStart
GROUP BY category_id;
```

### Totals by subject or activity for a day

```sql
SELECT category_id, subject_id, activity_id,
       SUM(MIN(COALESCE(end_at, :now), :dayEnd) - MAX(start_at, :dayStart)) AS seconds
FROM sessions
WHERE user_id = :uid AND deleted_at IS NULL
  AND start_at < :dayEnd AND COALESCE(end_at, :now) > :dayStart
GROUP BY category_id, subject_id, activity_id;
```

### Sessions for a day, newest first

```sql
SELECT * FROM sessions
WHERE user_id = :uid AND deleted_at IS NULL
  AND start_at < :dayEnd AND COALESCE(end_at, :now) > :dayStart
ORDER BY start_at DESC;
```

### Weekly or monthly trend

Run the totals query once per day in the range (7 or ~30 calls is fine at this scale), or group by a computed day bucket if you later need speed.

### Search notes (after v4)

```sql
SELECT s.* FROM sessions s
JOIN sessions_fts f ON f.rowid = s.rowid
WHERE sessions_fts MATCH :q AND s.user_id = :uid AND s.deleted_at IS NULL
ORDER BY s.start_at DESC;
```

## 8. Testing strategy and milestone gates

### Test layers

| Layer | Tooling | What it covers |
|---|---|---|
| Unit | XCTest / Swift Testing | Models, time math, services with a fake `Clock` |
| Database / integration | In-memory GRDB | Migrations, repositories, constraints, queries, user isolation |
| UI flows | XCUITest | Full user journeys on the simulator |
| Manual device | Checklist per milestone | Things simulators cannot prove: backgrounding, notifications, lock screen, force-quit |
| Edge-case suite | Dedicated tests | Midnight, DST, timezone change, app killed mid-session, check-in boundaries |

### Rules for every milestone

1. Tests are written alongside the code, not after.
2. The full suite (unit + integration + UI) must pass with zero failures and no tests skipped or disabled in that milestone.
3. Line coverage target: **90%+ for Core/ (database, repositories, services)**, 70%+ overall. Check the Xcode coverage report; fill gaps before signing off.
4. Every bug found gets a regression test.
5. The manual device checklist for that milestone is run on a real iPhone and ticked off.
6. A short sign-off note is added to the repo (`TESTING.md`): what was tested, what was found, what was fixed.
7. Only then does the next milestone begin.

### Per-milestone gates

| Milestone | Must be proven |
|---|---|
| M1 Foundation | Migration v1 applies on an empty DB and is idempotent; every constraint rejects bad data (end before start, second running session, duplicate category name, invalid subcategory kind, `end_reason` set while running, missing `end_reason` on an ended session); soft-deleted rows are excluded from reads; `Clock` fakes work |
| M2 Users | Strict isolation between users in every repository method; creating a user seeds the expected defaults (Study and Workout with their activities); switching users switches all data; last active user is remembered across relaunch |
| M3 Categories & subcategories | Add, rename, archive, reorder; archived items hidden from pickers but present in history; uniqueness rules; seed data per user; deleting a category with history is handled safely |
| M4 Timer | Start with and without sub categories; stop records the exact tap time; stop-note sheet: add note, skip, dismiss, edit later; one running session enforced; **starting while running shows the confirmation; Cancel leaves the running session untouched; confirming ends the old session at tap time and starts the new one atomically, and a failure in the second step leaves the old one running**; kill-and-relaunch recovery; last choices pre-selected; rapid double-tap on Start/Stop creates no duplicates |
| M5 Check-ins | Only one check-in pending at a time; scheduled on start, cancelled on stop/stopAndStart; **Still going** increments the count and schedules the next; **Stop** action ends the session; **unanswered rule**: ends at exactly the first unanswered check-in's due time with `end_reason = unanswered_check_in`; boundary tests at `T`, `T + interval`, and one second either side; answering late but inside the window counts; several answered then one ignored; reconcile is idempotent and runs on launch, foreground, and before reads; banner shown once; reboot or dropped notification gets rescheduled; permission-denied path works; notification text shows the right subject and elapsed time; no stale notifications after switching users |
| M6 Today screen | Totals correct for: single session, many sessions, running session, auto-ended session, session crossing midnight, DST change days, user timezone change; per-subject and per-activity breakdown matches raw data |
| M7 History, editing, search | Edit start/end/category/sub categories/note with validation; editing the end time of an auto-ended session; overlap warnings; delete and undo; auto-ended sessions flagged; FTS search matches, ignores deleted rows, and stays in sync after edits; large data set (e.g. 10,000 sessions) stays fast |
| M8 Polish | Accessibility (VoiceOver labels, Dynamic Type), dark mode, empty states, CSV export contents verified against the database |

### Manual device checklist (run for every milestone that touches the timer or notifications)

- [ ] Start a timer, lock the phone, wait, unlock: elapsed time is correct
- [ ] Start a timer, force-quit the app, reopen: timer still running with the right elapsed time
- [ ] Start a timer, reboot the phone, reopen: timer recovered and a check-in is pending
- [ ] Start a second timer while one runs: confirmation appears; both Cancel and Stop-and-start behave correctly
- [ ] Receive a check-in on the lock screen; tap **Still going**; confirm the next one arrives; then tap **Stop** on a later one
- [ ] Ignore a check-in for longer than its window, then open the app: the session ended at the check-in time and the banner appears; **Edit end time** works
- [ ] Change the phone's timezone and check Today totals
- [ ] Turn on Airplane mode: everything still works
- [ ] Deny notification permission: app still works and explains how to enable it

(For speed, a debug-only setting shortens the check-in interval to 1 minute during testing. It must be removed or hidden in release builds.)

## 9. Milestones and tasks

### M1: Project and database foundation (done; Mac confirmation pending)
- [x] Swift package `DayLogCore` (iOS 17 / macOS 14) with GRDB via Swift Package Manager
- [x] `AppDatabase` (database file in Application Support, `DatabasePool`; in-memory for tests)
- [x] Migration v1 in `Migrations.swift`; runs on launch
- [x] `User`, `Category`, `Subcategory`, `Session` records
- [x] `AppClock` protocol (named to avoid Swift's built-in `Clock`) with system and fixed implementations
- [x] M1 gate tests; results in `TESTING.md`
- [ ] Run `swift test` on a Mac and sign off in `TESTING.md`

### M2: Users (done; Xcode walkthrough pending)
- [x] `UserRepository` (create with default categories in one transaction, list, find, rename, soft delete that cascades)
- [x] Migration v2: unique, case-insensitive profile names
- [x] `CategoryRepository` read access (writes arrive in M3)
- [x] `CurrentUserStore` remembers the last active profile; stale or corrupted values are forgotten
- [x] `ActiveUserController` (`@Observable`) and `AppEnvironment` composition root
- [x] SwiftUI: profile picker, create-profile sheet, Settings with Rename and **Switch user** (syntax-checked only)
- [x] M2 gate tests, schema script extended, deliberate-breakage checks; results in `TESTING.md`
- [ ] Build the app in Xcode, walk through `DayLogApp/README.md`, run the manual checks, sign off

### M3: Categories and subcategories (done; Xcode walkthrough pending)
- [x] `CategoryRepository` writes: add, rename, color and icon, archive, restore, reorder, delete (only without history)
- [x] Migration v3: case-insensitive unique category and sub category names
- [x] `CategoriesController` (`@Observable`) shared by Home and Settings
- [x] Settings > Categories and a category screen to add, rename, reorder, archive, restore and delete categories, subjects and activities (syntax-checked only)
- [x] First-run "Add your first subject" card on Home, with "Not now" remembered per profile
- [x] M3 gate tests (239 total), schema script extended, deliberate-breakage checks; results in `TESTING.md`
- [ ] Build the app in Xcode, walk through `DayLogApp/README.md`, sign off

### M4: Timer with sub categories and stop notes (done; ran on the simulator, device checks pending)
- [x] `TimerService` start / stopAndStart / stop / setNote with transactional rules, plus ownership and kind validation
- [x] `TimerController` (`@Observable`): start sheet, switch confirmation, stop + note sheet, recovery, recent sessions
- [x] Start sheet with subject and activity pickers, pre-selected from the last session, plus "Start without details"
- [x] Switch confirmation dialog when a session is already running
- [x] Running card with live elapsed time and sub categories
- [x] Stop flow: end time recorded at tap, then optional note sheet (save / skip); notes editable later from Recent on Home
- [x] Recover the running session on launch and when returning to the foreground
- [x] M4 gate tests (300 total) and deliberate-breakage checks; results in `TESTING.md`
- [ ] XCUITest for start → stop → note and for the switch confirmation (needs Xcode)
- [ ] Build in Xcode, run the manual checklist on a device, sign off

### M5: Check-in notifications and auto-end (done; Xcode and device checks pending)
- [x] `CheckInScheduler` (the plan's ReminderService): one check-in per running session, cancel, reschedule on launch/foreground, every profile
- [x] Notification category with **Still going** and **Stop** actions; `NotificationCenterAdapter` is the delegate
- [x] Permission explanation on the first start, denied-state hint and "Open iOS Settings" in Settings
- [x] `answerCheckIn`, `reconcile`, `reconcileAll` implementing the unanswered rule; run on launch, foreground, notification answers and every timer change
- [x] "Timer stopped" banner with Edit end time, Add note and Done
- [x] Debug-only 1-minute interval toggle in Settings
- [x] M5 gate tests (368 total) and deliberate-breakage checks; results in `TESTING.md`
- [ ] Build in Xcode, run the manual checklist on a real device, sign off

### M6: Today screen (done; Xcode checks pending)
- [x] `SummaryService`: day and week totals, sessions clamped to the period (a session crossing midnight is split), running sessions count to now; controllers call `reconcile` first (without counting as opening the app)
- [x] Today tab: total, totals per category (`1h 25m`), subject and activity breakdown (with "No subject" / "No activity" buckets), session list with notes, previous/next day (never past today), refreshes every 30 seconds
- [x] Day boundaries from the profile's time zone (or the phone's); 23- and 25-hour days on daylight-saving changes
- [x] M6 gate tests and deliberate-breakage checks; results in `TESTING.md`
- [ ] Build in Xcode and run the M6 "What to try" list

### M7: History, editing, search (done; Xcode checks pending)
- [x] History tab: week view (stacked bar chart per category, a row per day, category totals) and day view; previous/next (never past now); tap a day to open it
- [x] Session Detail: edit start/end/category/subject/activity/note; delete with confirmation and Undo; auto-ended badge
- [x] Validation (`SessionEditor`): start and end not in the future, end not before start, a running session keeps no end; unchanged archived choices stay valid, new ones must be active and belong to the category
- [x] Overlap warning ("Save anyway?") when changed times overlap other sessions
- [x] Migration v4 (FTS5) and note search in History
- [x] Performance test with 10,000 sessions
- [x] M7 gate tests and deliberate-breakage checks
- [ ] Build in Xcode and run the M7 "What to try" list

### M8: Polish (done; Xcode checks pending)
- [x] Settings > Check-ins: interval per profile (15, 30, 45 or 60 minutes) for new timers; the debug 1-minute toggle still wins
- [x] Settings > Days and weeks: first day of the week; follow the phone's time zone or pick one
- [x] Settings > Your data: CSV export of the profile's sessions (share sheet)
- [x] App icon (1024 px PNG to drop into the asset catalog), empty states on Today and History, VoiceOver labels on icon-only buttons, system text styles (Dynamic Type) and semantic colours (dark mode)
- [x] M8 gate tests (CSV checked against the database) and deliberate-breakage checks
- [ ] Optional, not built: Home Screen widget and Live Activity for the running timer (needs a widget extension target in Xcode; good next step once the app runs on a phone)
- [ ] Final full manual pass on a phone (VoiceOver, largest text size, dark mode)

### M8.1: Screens matched to the Daily Logger designs (done; Xcode checks pending)
Prak asked (2026-12-18) for the screens to follow the "Daily Logger Screens" design artifact, and reported that Start
was missing from the start sheet (it sat below the pickers, off-screen in the half-height sheet).
- [x] Theme from the designs: warm background, white cards, Study blue #3340C4, Workout orange #E8742F (new profiles), rounded display font, dark-mode partners
- [x] Today: date, "Today", Logged today card (stacked bar + legend), big start card per category, running timer bar, today's sessions
- [x] Start sheet: activity tiles, subject chips, + Add subject, check-in note, **Start timer pinned to the bottom**
- [x] Timer running: full screen in the category colour, ring to the next check-in, "Next check-in in N min", Stop session
- [x] Session complete: length, what, when, optional note, Save session, Discard (deletes the session)
- [x] History: week day strip, day totals, session cards, + Add a manual entry, search, delete with Undo
- [x] Charts tab: Day / Week / Month, stacked hours chart, per-category totals with session counts, best day
- [x] Core additions with tests: `ManualEntryController` + `SessionEditor.addManual`, `ChartsController`, `SummaryService.month`, `CategoryTotal.sessionCount`, `PeriodSummary.bestDay`, `TimerController.addSubjectToDraft` / `discardJustStopped`, History day strip helpers
- [ ] Not built from the designs: the "Edited" badge, the "I am done" notification wording (DayLog says Stop)

### M8.2: Goals (done; Xcode checks pending)
Prak chose "Include Goals now" on 2026-12-18.
- [x] Migration v5 `goals` table with versions (see section 4); schema script checks
- [x] `GoalService`: create, edit (versioned), pause/resume/archive, delete, progress for the current period, the last 4 periods, what a session counts toward and what it added
- [x] Goals tab: Active / Paused / Past, ring, "7h 2m of 10h · Repeats weekly", dots for the last 4 periods and "Hit 3 of last 4 weeks"; one-off goals show "Until Feb 10" and "One-off goal, N weeks left"; long-press to pause, resume, archive or delete; tap to edit
- [x] New goal: activity, optional sub-category (Any, activities, subjects), Time spent or Sessions, target stepper (half hours or sessions), Daily / Weekly / Monthly, "Renew every week" (off = one-off goal with an Until date), summary sentence, Save goal
- [x] Today: a Goals card with a ring per active goal
- [x] Start sheet "Counts toward", goal lines on the running timer, "Goal progress" on Session complete ("+42m, now 8h 2m of 10h")
- [x] Tests (35 new) and deliberate-breakage checks

### M10: Web version (built 2026-12-21; device checks pending)
Prak couldn't install the iOS build and asked for a website on the cheapest hosting.
- [x] `web/src/core`: the iOS core rules ported to TypeScript (profiles, categories, sub categories, timer, check-ins, editing, search, summaries, goals, CSV), plus backup and restore
- [x] Storage: IndexedDB in the browser (one object store per table, same columns in camelCase, UUIDs, `updatedAt`, soft deletes); open tabs stay in step
- [x] Screens: profile picker, Today, start sheet, switch confirmation, running timer, session complete, check-in prompt, auto-end banner, History (week and day, search, manual entry, edit, delete with undo), Goals, Charts, Settings (profile, categories, check-in interval, week start, CSV, backup, install help)
- [x] Installable (web app manifest, Home Screen icon from the iOS icon) and offline (service worker)
- [x] Hosting: GitHub Pages from the `gh-pages` branch, built and published by `.github/workflows/web.yml` on every push to `main`
- [x] Tests: 82 unit and storage tests (Vitest, 98% line coverage of `web/src/core`), 13 browser flows (Playwright, Chrome)
- [ ] Prak: turn on GitHub Pages once (Settings > Pages > Deploy from a branch > `gh-pages`), then open the site on both iPhones and Add to Home Screen
- [ ] Device checks in Safari on iPhone (see TESTING.md, "Not verified")

### M9: Later
- Distribution to the second phone (TestFlight requires the Apple Developer Program); handled later
- Backend with accounts and sync (rows are already UUID-keyed with `updated_at` and soft deletes)
- Browser extension or web client against the same backend
- HealthKit import for the Workout category, streaks

## 10. Decisions log

| # | Question | Decision |
|---|---|---|
| 1 | Starting a timer while one is running | Ask for confirmation, then stop and start atomically |
| 2 | Forgotten timers | Session ends at the first unanswered check-in |
| 3 | Category name | "Workout" (not Gym), with activities Walk, Run, Strength training |
| 4 | Day rollover | Midnight only, no custom rollover for now |
| 5 | Getting the app onto the second phone | Handled later |
| 6 | Profile names (M2) | 1 to 40 characters, trimmed, unique among live profiles (A to Z case-insensitive), enforced by the database |
| 7 | Deleting a profile (M2) | Soft delete that also soft-deletes its categories, sub categories and sessions, in one transaction; the name is freed |
| 8 | "Switch user" (M2) | Returns to the picker but keeps the last profile remembered, so relaunching re-enters it |
| 9 | Fresh install / first profile (M2) | Shows an empty state; creating a profile enters it immediately. No auto-selection when profiles exist and none is remembered |
| 10 | Category and sub category names (M3) | Same rules as profile names: unique ignoring A to Z case, enforced by the database (migration v3) |
| 11 | Deleting a category, subject or activity (M3) | Allowed only if no session uses it; otherwise archive. Archived items keep their name and can be restored (to the end of the list) |
| 12 | Archiving with a running timer (M3) | A category with a running timer can't be archived or deleted; a subject or activity in use can be archived |
| 13 | Which sub category kinds a category has (M3) | Any category can have both subjects and activities |
| 14 | First-subject prompt (M3) | A card on Home (not a pop-up) while the profile has no subjects and has a Study category; "Not now" hides it for that profile |
| 15 | Switching timers (M4) | After "Stop and start", the note sheet opens for the session that was stopped |
| 16 | Tapping Start for exactly what is already running (M4) | Treated as a double tap: nothing happens, no dialog |
| 17 | Notes (M4) | Optional, trimmed, up to 2,000 characters; editable later from Recent on Home (History screen comes in M7) |
| 18 | Notifications off or not allowed (M5) | No check-ins, timers run until stopped; check-ins that would have been shown count as answered, so allowing notifications later never ends a timer retroactively |
| 19 | Several profiles on one phone (M5) | Each running timer gets its own check-in, with the profile name in the text; opening the app answers only the signed-in profile's check-in |
| 20 | A due check-in swiped away (M5) | Not shown again; the session ends when its window closes |
| 21 | Window edge (M5) | Opening the app answers in [T, T + 30 min); a "Still going" tap counts up to T + 30 min inclusive; the session ends from T + 30 min + 1 s |
| 22 | Day and week boundaries (M6) | Local midnight in the profile's time zone (the phone's unless set); weeks start Monday unless set. A session is split across the days it touches; totals never count a second twice |
| 23 | Opening Today or History (M6, M7) | Applies the check-in rules but does not count as answering a check-in (only coming back to the app does) |
| 24 | Editing a running session (M7) | Only its start, category, subject, activity and note; check-ins already due after moving the start count as answered, so an edit never auto-ends it |
| 25 | Archived choices on old sessions (M7) | Kept when unchanged; a session can't be moved to an archived category, subject or activity |
| 26 | Overlapping sessions (M7) | Allowed, with a warning when times change |
| 27 | Undo after another timer started (M7) | A deleted running session comes back ended at the moment it was deleted |
| 28 | Check-in interval setting (M8) | Per profile: 15, 30, 45 or 60 minutes, for timers started after the change; stored on each session |
| 29 | CSV format (M8) | RFC 4180, CRLF, local times in the profile's time zone, oldest first, deleted sessions left out; text starting with = + - @ gets a leading apostrophe so spreadsheets don't run it |
| 30 | Screen design (M8.1) | Follow the "Daily Logger Screens" designs; DayLog keeps its own rules where they differ (sessions split at midnight, Monday weeks by default) |
| 31 | Discard on Session complete (M8.1) | Deletes the session (soft delete), after a confirmation |
| 32 | Goals (M8.2) | Built now (Prak's choice). Daily, weekly or monthly targets in time or sessions, for a category or one of its subjects or activities |
| 33 | What counts toward a goal (M8.2) | Time goals: seconds inside the period, split at the edges like every total; a running timer counts up to now. Session goals: sessions that start in the period and last at least 10 minutes |
| 34 | When a new goal starts (M8.2) | At the start of the current period, so time already logged this week counts |
| 35 | Editing a goal (M8.2) | A new target applies from now; past periods keep the old one. "Renew" off makes a one-off goal that runs until a chosen day (default: the end of the current period) |
| 36 | Platform after the install problem (M10) | A website (installable to the Home Screen, works offline) instead of the iOS build for now |
| 37 | Hosting (M10) | GitHub Pages: free, from the existing DayLog repository. No server, no backend: data stays in each phone's browser |
| 38 | Check-ins on the web (M10) | A website can't notify while it is closed. A check-in only ends a session if it was shown (on screen, or as a notification while the page is open in the background) and then went unanswered for one more interval; the session ends at the check-in's due time. Check-ins that fell due while the page was closed are asked about on return ("Still going" / "Stop now" / "I stopped earlier…") |
| 39 | Time zone on the web (M10) | Days and weeks follow the device's time zone; the per-profile time zone setting is not offered |
| 40 | Backups (M10) | Settings can download a JSON backup of everything on the device and restore one (rows merged by id, newer `updatedAt` wins), because clearing Safari's website data deletes the logs |
| 41 | Overlap warning on edit (M10) | Shown only when the times are new or changed, not for a note or category edit |

## 11. Known gaps (found while building; each has an owner milestone)

- **M4 (handled in the service):** the database alone does not stop a session pointing at another profile's category, or a subject id used as an activity. `TimerService` validates both, so the app can't create such rows.
- **Any time:** name case folding covers A to Z only (profiles, categories, sub categories).
- **M3 (accepted):** the first-subject prompt looks for a category named Study; renaming it first hides the prompt.
- **M7 (accepted):** a VACUUM would desync the notes index (see migration v4); the app never runs one.
- **M6 (accepted):** a session row on Today shows the session's full length; only the totals are clamped to the day.
- **M8.2 (accepted):** a session goal counts a session in the period it started in, even if it runs past midnight into the next period.

- **M10 (accepted):** browser storage can be cleared by the user (Safari > Clear History and Website Data); Settings explains this and offers backups. Data on two phones is separate, like the iOS plan, until a sync backend exists.
- **M10 (accepted):** iOS Safari only allows web notifications for sites added to the Home Screen, and only while the page runs; DayLog asks on return instead.

## 12. Still open (small, can wait until the milestone)

- **M5 (built as planned; easy to change):** opening the app inside a check-in's window counts as answering it, and the window is one interval (30 minutes).
