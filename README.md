> **Web version:** DayLog also runs as a website that installs on the iPhone Home Screen. See [`web/README.md`](web/README.md).

# DayLogCore

The data layer and app logic for **DayLog**, an offline-first iOS time logger (Study / Workout sessions with sub categories,
notes, and check-ins). Milestones 1 to 8 of `PLAN.md`: database, models, clock, profiles, categories with their subjects and activities, the timer with notes, check-in notifications with auto-end, Today and History with editing and note search, settings, CSV export, and the tests that gate them.

It is a Swift package so it can be built and tested on its own. The iOS app target is in `DayLogApp/` (see its README).

## Run the tests (on a Mac with Xcode 15+)

```bash
cd DayLogCore
swift test                          # 526 Swift tests
swift test --enable-code-coverage   # also writes coverage data (see TESTING.md)
python3 scripts/verify_schema.py    # 50 constraint checks against real SQLite, no Swift needed
```

Or open `Package.swift` in Xcode and press Cmd-U.

## Layout

```
Package.swift                          GRDB 7 dependency, iOS 17 / macOS 14
Sources/DayLogCore/
  Database/
    AppDatabase.swift                  connection, foreign keys on, runs migrations (in-memory / on-disk)
    Migrations.swift                   v1 core tables, v2 unique profile names, v3 case-insensitive category names, v4 notes search (FTS5), v5 goals
  Models/                              User, Category, Subcategory, Session, Goal (GRDB records), SoftDeletable, UserSettings
  Repositories/
    UserRepository.swift               create (with default categories), list, find, rename, soft delete (cascades)
    CategoryRepository.swift           categories and sub categories: add, rename, recolor, archive, restore, reorder, delete
  Services/
    Clock.swift                        AppClock protocol, SystemClock, FixedClock
    DefaultData.swift                  the categories and activities every new profile starts with
    CurrentUserStore.swift             remembers the last active profile (UserDefaults in the app, in memory in tests)
    TimerService.swift                 start / stop / switch (atomic) / notes / last choices / recovery, with validation
    CheckIns.swift                     CheckInScheduler (keeps notifications in step, handles answers), texts, identifiers
    TimeFormat.swift                   "1:02:03" and "1h 25m"
    SessionEditor.swift                editing with validation, overlaps, delete and undo, note search
    CSVExport.swift                    RFC 4180 export of a profile's sessions
    GoalService.swift                  goals: create, versioned edits, pause / archive / delete, progress, history, impact
    GoalText.swift                     "Study, 10 h a week", "7h 2m of 10h", "Hit 3 of last 4 weeks", "+42m, now ..."
  Summary/
    SummaryService.swift               day and week totals with subject/activity breakdowns (time zone and DST aware)
  App/
    ActiveUserController.swift         @Observable: who is signed in, create / select / switch / rename / delete
    TimerController.swift              @Observable: start sheet, switch confirmation, stop + note sheet, recent sessions
    CategoriesController.swift         @Observable: a profile's categories for Home and Settings > Categories, first-subject prompt
    TodayController.swift              @Observable: the Today tab (one day, previous / next)
    HistoryController.swift            @Observable: History (week / day, search, delete + undo) and Session Detail
    PreferencesController.swift        @Observable: check-in interval, week start, time zone, CSV export
    LoggerControllers.swift            @Observable: manual entry, Charts (day / week / month)
    GoalsController.swift              @Observable: Goals tab (Active / Paused / Past) and New goal / Edit goal
    AppEnvironment.swift               builds everything once (live() for the app, inMemory() for tests and previews)
Tests/DayLogCoreTests/                 XCTest suites
DayLogApp/                             SwiftUI screens for the iOS app (not compiled yet; see its README)
scripts/verify_schema.py               runs the exact migration SQL through SQLite and checks every rule
TESTING.md                             gate checklists and results for M1 to M8.2
```

## Behavior worth knowing (milestone 2)

- **Profiles.** Names are trimmed, 1 to 40 characters, and unique among live profiles (case-insensitive for A to Z; the
  database enforces this). Creating a profile also creates its Study and Workout categories and their default activities, all
  in one transaction: either everything is created or nothing is.
- **Deleting a profile** soft-deletes it and everything it owns (categories, sub categories, sessions) in one transaction.
  Nothing is physically removed, and the profile's name becomes available again.
- **Last active profile.** Remembered in `UserDefaults`. "Switch user" returns to the picker but keeps the remembered profile,
  so relaunching re-enters it; choosing another profile replaces it. A remembered profile that no longer exists is forgotten.
- **Errors** never throw out of `ActiveUserController`; they become a readable `errorMessage` for the screen.

## Behavior worth knowing (milestone 3)

- **Names** of categories, subjects and activities follow the profile-name rules: trimmed, 1 to 40 characters, unique ignoring
  A to Z case (within a profile for categories; within one category and kind for subjects and activities). The database
  enforces it too (migration v3).
- **Archive vs delete.** Archiving hides an item from Home and the pickers; its sessions keep pointing at it, and it can be
  restored (it goes to the end of its list). Delete is only allowed when no session uses the item, so history can never lose
  its category, subject or activity. An archived item keeps its name: adding a new one with that name says to restore it.
- **A category with a running timer can't be archived or deleted.** A subject or activity in use by the running timer can be
  archived (the running session keeps it).
- **Any category can have subjects and activities.** Study starts with three activities and no subjects; Workout starts with
  three activities.
- **First-subject prompt.** Home shows "Add your first subject" while the profile has no subjects and has a category called
  Study. "Not now" hides it for that profile for good.

## Behavior worth knowing (milestone 4)

- **The running timer lives only in the database** (`end_at IS NULL`), so it survives force-quits and reboots; elapsed
  time is always `now - start_at`.
- **Start never replaces a running timer silently.** The app asks "Stop X and start Y?"; confirming ends the old one at that
  moment and starts the new one in the same transaction, so a failure leaves the old one running. Starting exactly what is
  already running does nothing (double tap).
- **Stop records the moment of the tap**, then offers an optional note. Skipping or swiping the sheet away keeps the
  session. Notes can be edited later from Recent on Home.
- **Validation:** only the profile's own active category, and only active subjects/activities of that category and of the
  right kind, can be used to start a timer.

## Behavior worth knowing (milestone 5)

- **Check-in n is due at `start + n x 30 min`**; only the next one is ever scheduled. "Still going" (or opening the app,
  or tapping the notification) answers it; "Stop" ends the timer at the tap.
- **An unanswered check-in ends the session at that check-in's due time**, once its 30-minute window has passed. The app
  then shows a "Timer stopped" banner once, with Edit end time and Add note.
- **Without notification permission** there are no check-ins and timers run until stopped.
- **`TimerController.load()` is "the user opened the app"**; `refresh()` just re-reads (used after a notification answer).
- The iOS side is `DayLogApp/NotificationCenterAdapter.swift`; it only translates, so it stays small.

## Behavior worth knowing (milestones 6 to 8)

- **Days are local midnight to midnight** in the profile's time zone (the phone's unless set in Settings), so a
  daylight-saving day is 23 or 25 hours. Totals clamp each session to the day or week; a session crossing midnight is
  split and never counted twice. A running session counts up to now.
- **Reading Today or History applies the check-in rules** but does not count as answering a check-in.
- **Editing (`SessionEditor`)**: times can't be in the future and the end can't be before the start; a running session
  has no end (Stop ends it). Changing a running session's start counts any check-ins already due as answered. Old
  archived choices stay valid; new ones must be active. Overlaps are allowed but reported first.
- **Delete is soft** and can be undone. Undo of a running session that was replaced in the meantime brings it back ended
  at the moment it was deleted.
- **Goals** (migration v5) are versioned: a new target applies from now and past periods keep the old one. Time goals add up seconds inside the period (split at the edges); session goals count sessions of 10 minutes or more that start in it.
- **Note search** uses FTS5 (migration v4): word starts, any order, case and accents ignored, operators treated as text.
  Never run `VACUUM` without `rebuildSearchIndex()` afterwards (rowids could change).
- **Check-in interval**: debug 1-minute override, else the profile's setting (15/30/45/60), else 30 minutes. Stored on
  each session when it starts.
- **CSV**: CRLF line ends, quoted where needed, local times, deleted sessions left out, formula-looking text prefixed
  with an apostrophe.

## Things to remember when writing queries

- **UUIDs are stored as uppercase text** (36 characters), enforced per model by
  `databaseUUIDEncodingStrategy(for:)`. This must be declared as a *method*: declared as a property it compiles but GRDB
  silently ignores it and stores 16-byte blobs (this bug was caught by the tests). `Session.fetchOne(db, key: uuid)` and
  `Column("id") == id.uuidString` both work. In raw SQL, pass `uuid.uuidString`.
- **Read through `Model.live`, not `Model.all()`**, so soft-deleted rows never leak into the app.
- **Scope every query by `user_id`.** The repositories do; the database does not stop a session from pointing at another
  profile's category (see "Known gaps" in TESTING.md).
- **Times are UTC epoch seconds** (`Int64`). Convert to local days in the service layer, never in SQL.
- **Bump `updated_at` on every change** (`softDelete` already does).
- **Async tests on `@MainActor` classes:** declare test methods `async throws`, otherwise SwiftPM's generated test list fails
  to compile on Linux. Inside them, GRDB's `write` needs `await`.
