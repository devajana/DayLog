# Testing

**Gate rule (from the plan):** a milestone is not done until every item in its checklist is ticked. The next one does not start before that.

## Update: web version (M10), 2026-12-21

| Check | Result |
|---|---|
| Unit and storage tests (`cd web && npm test`, Vitest, jsdom, time zone America/New_York so DST days are covered) | **82 passed, 0 failed** |
| Line coverage of `web/src/core` (`npm run coverage`) | **99.5% lines, 98.4% statements, 93.6% branches** |
| Browser flows (`npm run e2e`, Playwright driving Chrome 158 at an iPhone-sized 390×844 viewport, against the production build) | **13 passed, 0 failed** |
| Type check and production build (`npm run build`) | **Pass** (about 99 KB of JavaScript, 30 KB gzipped) |

What the unit and storage tests cover:
- **Store:** all-or-nothing writes, reads see pending writes, copies (no accidental edits), read-only reads, save failures reported, subscribers, reload. **IndexedDB** (fake-indexeddb): every table round-trips and survives reopening; other tabs are told about changes.
- **Profiles and categories:** seeding, name rules (empty, 41 characters, duplicates ignoring case), rename, delete cascades (and only for that profile), settings validation; category and sub category add, rename, color and icon, archive (not with a running timer), restore at the end, archived names reserved, reorder with an exact list, delete only without history (cascading to sub categories and goals), first-subject prompt.
- **Timer:** start, stop at the tap, one running session, stop-and-start in one write (a failed switch keeps the old one), validation of category, subject and activity (archived, other profile), last choices, notes (trim, empty, 2,000 limit), end time fixes, "I stopped earlier".
- **Check-ins (web rules):** nothing before the interval; shown and answered; shown and ignored ends at the due time exactly one interval later (not a second before); answering too late ends instead; check-ins missed while the page was closed never end a session by themselves and "Still going" answers all of them; a check-in first shown on return gets a fresh window and still reads as "missed".
- **Editing and history:** manual entry rules, overlaps (running counts to now), edits keeping archived unchanged choices, auto-ended mark kept, running-session edits, delete and undo (running one restored ended if another started), notes search (prefix, case, accents, operators as text).
- **Summaries:** day totals and breakdowns, midnight split, running to now, zero-length sessions, weeks with any first day, months, best day, archived and unknown categories, 23- and 25-hour DST days.
- **Goals:** start of period, validation, session goals (10-minute minimum, start in period, sub category filter, running timer), time goals split at edges, versioning (past weeks keep the old target), in-place schedule edits, pause, archive, delete, one-off goals, history and all wording.
- **CSV and backup:** RFC 4180 escaping, formula defusing, local times, multi-day end, running and auto-ended rows, file names; backup round trip to an empty device, re-import changes nothing, newer rows win, a second running session is skipped, old rows get defaults, non-backups refused.

What the browser flows cover (each also fails on any page error or console error):
1. Profiles: create, duplicate name refused, second profile, data kept apart, active profile remembered after reload, rename, delete.
2. Timer: add a subject from the start sheet, start with subject and activity, live clock, survives a reload, stop, note, last choices pre-selected.
3. Starting another timer asks first: Cancel keeps the old one; Stop and start switches and opens the note sheet.
4. Discard after stopping, then Undo.
5. Check-ins: prompt after 30 minutes, Still going, second prompt ignored for 31 minutes ends the session at the check-in, banner, Auto-ended badge, Edit end time.
6. Page hidden for 2 hours (phone locked): nothing ends; on return the "has been running since" question appears; "I stopped earlier" ends it at the first check-in.
7. History: week strip and totals, day view, manual entry, overlap warning, edit a note, search, delete with undo.
8. Manual entry with the end before the start shows a clear error.
9. Goals: create (stepper, period), edit to sessions, shown on Today and the start sheet, "+1 session, now 1 of 3 sessions" on stop, pause, delete.
10. Charts: week and month totals, best day, previous and next.
11. Settings: add a category (duplicate refused), emoji icon, reorder, add an activity, archive and restore; Today follows the order.
12. Settings: 15-minute check-ins apply to the next timer; CSV download (header, escaping, formula defusing); backup download, wipe the browser, restore.
13. Two tabs stay in step.

**WebKit (Safari's engine), 2026-12-21:** the same build, served at `/DayLog/` like GitHub Pages, driven through
WebKitGTK 2.52 (MiniBrowser + WebDriver, Safari 605.1.15 user agent) at 390×844 by `web/tests/webkit/flows.py`:
**8 of 8 flows passed** (profiles and reload, timer with subject/activity/note, switch confirmation, check-in answered
and ignored with end-time fix via the date-time picker, page hidden 2 hours then "I stopped earlier", history manual
entry/edit/search/delete/undo, goals, charts and categories). Screens rendered the same as in Chrome. Playwright's own
WebKit build couldn't be downloaded here (blocked host), so these flows use Selenium instead.

**Not verified (no device here):**
- Safari on an actual iPhone or iPad (WebKitGTK is the same engine but not iOS Safari): Add to Home Screen, full-screen launch, the icon, offline start, and how iOS treats storage for a Home Screen app. Chrome on Android likewise.
- The service worker (offline) and background notifications: they only run on https, so they get their first real run on GitHub Pages.
- The GitHub Pages deployment itself: the workflow file is written but runs only after Pages is turned on.
- The Swift app is unchanged and was not rebuilt.

## Update: goals (M8.2)

| Check | Result |
|---|---|
| Swift tests (`swift test`) | **526 passed, 0 failed** (35 new: `GoalDatabaseTests` 4, `GoalTests` 31) |
| Line coverage of `Sources/DayLogCore` | **98.5%** (4,081 of 4,144 lines). New files: `Goal` 100%, `GoalText` 100%, `GoalService` 98.6%, `GoalsController` 97.6% |
| Schema checks (`scripts/verify_schema.py`) | **67/67 pass** (17 new for migration v5) |
| Deliberate-breakage checks on the goal code | **20/20 caught** (100/100 across all milestones). Each one breaks one rule on purpose and the goal tests must fail: one-off end not applied, time not split at the period edge, a 10:00 session not counted, sessions counted by overlap instead of start, running timer ignored, history judged by the new target, history order, a target edit not versioned, paused or ended goals still listed on the start sheet, subject filter ignored, profile / category / subject deletes leaving goals behind, hits counted as misses, stepper going below half an hour, zero-length versions kept, an end date equal to now allowed, a goal starting now instead of at the period start, the Paused tab ignoring status |
| New SwiftUI files (`GoalsView`, and goal lines in `HomeView` and `TimerViews`) | **Syntax-checked only**, not compiled (no SwiftUI on Linux) |

What the goal tests cover:
- **Database:** the v5 table and indexes, every CHECK (metric, period, status, repeats, target > 0, one-off needs an end,
  end after start, effective dates in order, not both an activity and a subject, minimum session >= 0), foreign keys,
  one current version per goal, round trip of every column.
- **Engine:** a new goal starts at the start of the current day, week (Monday, or Sunday when set) or month in the
  profile's time zone; validation of category, sub-category kind and owner, archived choices, target limits (a week
  holds 168 hours, 100 sessions max), one-off end dates. Time progress splits sessions at the period edges and counts a
  running timer to now; deleted sessions, other categories and the other profile don't count. Session goals count
  sessions of 10 minutes or more that start in the period (exactly 10:00 counts, 9:59 doesn't). Daily and monthly
  windows. History of the last 4 weeks, oldest first, stopping at the goal's first week. Edits: a new target makes a
  new version from now and past weeks keep the old one; repeat and end date edit in place; two edits in the same second
  leave no empty version. Pause, resume, archive, delete (all versions). One-off goals stop at their end, mid-week ends
  cut the last period, "N weeks left" and "Ended Dec 18". What a start counts toward and what a stopped session added.
- **Cascades:** deleting a profile, a category or a subject soft-deletes the goals on it, and only those.
- **Screens' logic:** Goals tabs (an ended one-off goal is Past even if paused), row texts and dots; New goal defaults,
  sub-category list (activities then subjects), stepper limits, metric and period defaults, Renew off and Until date,
  summary sentence, saving and editing, errors; the start sheet, running timer and Session complete goal lines.

## Update: screens matched to the designs (M8.1)

- **491 tests pass** (13 new in `DesignScreensTests`: start sheet choices and Start, + Add subject, Discard, manual
  entries with validation and overlap warning, the History day strip, session counts, best day, months, the Charts
  controller). Coverage **98.5%** (3,214 of 3,262 lines). No deliberate-breakage run for this update.
- **The Start button bug:** the start sheet opened at half height, and with the activity list shown inline, Start sat
  below the fold. The new sheet opens full height and pins Start timer to the bottom, so it is always visible.
- The rebuilt screens (`Theme`, `HomeView`, `TimerViews`, `HistoryView`, `ChartsView`) are syntax-checked only.

## Results after milestone 8 (Linux, Swift 6.0.3, GRDB 7.8.0, Ubuntu SQLite 3.45.1)

| Check | Result |
|---|---|
| Swift tests (`swift test`) | **478 passed, 0 failed, 0 skipped**, no compiler warnings |
| Line coverage of `Sources/DayLogCore` | **98.6%** (2,947 of 2,988 lines; target 90%) |
| Schema checks against real SQLite (`scripts/verify_schema.py`) | **50/50 pass** (3 new for migration v4) |
| Deliberate-breakage ("mutation") checks | **80/80 caught** (5 in M2, 10 in M3, 9 in M4, 12 in M5, 13 in M6, 21 in M7, 10 in M8; details below) |
| Performance, 10,000 sessions (debug build) | day 0.004 s, week 0.020 s, a week three years back 0.007 s, note search 0.003 s, overlap check 0.002 s |
| SwiftUI screens in `DayLogApp/` | **Up to M4: compiled and ran on the iPhone 17 Pro simulator with no code changes (Prak, 2026-12-18).** M5 to M8 screens (check-ins, Today, History, Session Detail, chart, settings, export) syntax-checked only |
| `swift test` on macOS | **Not yet** |

Tests per suite. M8 new: CSVExport 7, PreferencesController 6, CheckInIntervalSetting 4. M7 new: SessionEditor 26,
HistoryController 16 (History and Session Detail), NotesSearch 13, Performance 2. M6 new: Summary 23, TodayController 9,
UserSettings 4. Earlier: TimerService 36, CategoryManagement 35, UserRepository 31, CheckInRule 29, Constraint 27,
SubcategoryManagement 26, TimerController 23, CheckInScheduler 22, CategoriesController 20, ActiveUserController 20,
TimerControllerCheckIn 17, CurrentUserStore 13, SessionLogic 10, UserIsolation 10, Record 9, MigrationV2 8,
CategoryRepository 7, Migration 7, SoftDelete 5, Clock 4, MigrationV3 4, AppEnvironment 3, TimeFormat 2.

Uncovered lines: `AppEnvironment.live()` (deliberately untested: it would create a real database in the app folder and
use the system `UserDefaults`), and defensive error fallbacks (`?? "Couldn't ..."`, `?? Int.max`) that need a broken
database to reach.

### How it was run

- Linux (Ubuntu 24.04). The Swift toolchain came from a SwiftWasm release, which contains a normal native Linux compiler.
- To link on Linux, Ubuntu's SQLite lacks the optional *snapshot* API that GRDB references. In M2 I switched that code off in a
  throwaway copy of GRDB; in M3 I linked four do-nothing stand-in functions instead, leaving GRDB untouched. Nothing in
  DayLogCore uses snapshots and nothing in this project was changed for it. On a Mac, `swift test` needs no workaround.
- Apple-specific behavior is unverified: the real `Application Support` location on iOS and the iOS system SQLite version.

### Deliberate-breakage checks

Each of these was applied to a scratch copy of the code and the suite had to fail (it did).

Milestone 8:

| Breakage | Caught by |
|---|---|
| The profile's check-in interval is ignored | 4 tests (`CheckInIntervalSettingTests`, `PreferencesControllerTests`) |
| The profile's interval beats the debug 1-minute override | 2 tests |
| Week start not saved | 2 `PreferencesControllerTests` |
| CSV: commas not quoted | `testRowsMatchTheDatabase` |
| CSV: quotes not doubled | 3 tests |
| CSV: LF instead of CRLF line ends | 2 tests |
| CSV: deleted sessions exported | `testRowsMatchTheDatabase` |
| CSV: UTC instead of local times | 3 tests |
| CSV: formulas not defused | `testFormulasAreDefused` |
| CSV: a running session exported with 0 minutes | `testRowsMatchTheDatabase` |

Milestone 7:

| Breakage | Caught by |
|---|---|
| End before start accepted | 2 tests |
| End in the future accepted | `testTimesInTheFutureAreRejected` |
| A running session can be given an end | `testRunningSessionOnlyItsStartCanChange` |
| A newly picked archived subject accepted | `testNewArchivedChoicesAreRejected` |
| An unchanged archived subject rejected | `testArchivedChoicesThatAreUnchangedStayValid` (fails with an error) |
| Moving a running session's start makes it auto-end | 2 tests |
| Editing resets "ended at an unanswered check-in" | `testAutoEndedSessionKeepsItsBadgeAfterEditing` |
| Sessions that only touch count as overlapping | `testOverlapsAreFoundButAdjacentSessionsAreNot` |
| Deleted sessions count as overlapping | `testOverlapsWithRunningZeroLengthDeletedAndOtherProfiles` |
| Undo brings a running session back on top of a newer timer | `testUndoAfterAnotherTimerStartedEndsTheRestoredOne` (the database refuses it) |
| Search finds deleted sessions | 2 tests |
| Search finds another profile's notes | `testDeletedSessionsAndOtherProfilesAreNeverFound` |
| The typed text goes to FTS unescaped | 8 tests (operators and punctuation throw or mismatch) |
| No prefix matching | 7 tests |
| Notes index not updated when a note changes (trigger missing) | 11 tests |
| Notes written before v4 not indexed | `testUpgradingFromV3IndexesExistingNotes` |
| History ignores the week-start setting | `testUsesTheProfilesWeekStartAndTimeZone` |
| History's Next goes past now | 2 tests |
| Deleting a running timer leaves its check-in scheduled | `testDeletingTheRunningTimerCancelsItsCheckIn` |
| No overlap warning | `testDetailWarnsAboutOverlapsAndSavesWhenConfirmed` |
| Changing category keeps the old category's subject | `testDetailChoicesKeepArchivedCurrentValuesAndClearOnCategoryChange` |

Milestone 6 (the first run caught 11 of 13; see the note below the table):

| Breakage | Caught by |
|---|---|
| Totals not clamped at the end of the day | 4 tests (midnight crossing, running across midnight) |
| Totals not clamped at the start of the day | 3 tests |
| A running session counts nothing | 3 tests |
| Deleted sessions counted | `testDeletedOtherProfilesAndOtherDaysAreIgnored` |
| Another profile's sessions counted | `testDeletedOtherProfilesAndOtherDaysAreIgnored` |
| A session ending exactly at midnight also shows on the next day | `testSessionEndingExactlyAtMidnightBelongsOnlyToThatDay` |
| Days assumed to be 24 hours (daylight-saving bug) | 3 tests |
| Categories sorted by name instead of the profile's order | `testReorderedCategoriesFollowTheProfilesOrderNotTheAlphabet` (**added after this one survived**) |
| Breakdown not largest first | `testSubjectAndActivityBreakdownMatchesTheRawData` |
| Week ignores the week-start setting | `testWeekStartingSunday` |
| Next day can go past today | `testDayNavigationNeverGoesPastToday` |
| Opening Today counts as answering a check-in | `testReadingTodayDoesNotCountAsAnsweringACheckIn` |
| The profile's time zone ignored | `testUsesTheProfilesTimeZoneSetting` |

Note on M6: "categories sorted by name" first survived because Study and Workout are in alphabetical order anyway, so I
added a test that reorders them. "Next day past today" first survived because removing one of its two guards changes
nothing (the other still holds); removing both is caught, and that is the version in the table.

Milestone 5:

| Breakage | Caught by |
|---|---|
| Auto-end records "now" instead of the check-in's due time | 8 tests |
| Window boundary off by one second (`>=` instead of `>`) | 4 tests, incl. `testExactlyAtTheEndOfTheWindowStillRunning` |
| Opening the app doesn't answer a due check-in | 6 tests |
| Notifications off still auto-ends timers | 5 tests |
| "Still going" accepted for any check-in number | `testDuplicateEarlyStaleAndUnknownAnswersAreIgnored` |
| A stale "Stop" re-ends an already stopped session | `testStaleStopNeverStopsANewerTimer` |
| Stale notifications not removed | 10 tests |
| A due check-in the user swiped away is shown again (nagging) | `testADueCheckInSwipedAwayIsNotReshown` |
| Scheduling ignores the notification permission | 2 tests |
| A dismissed auto-end banner comes back | `testOpeningTheAppAfterAnIgnoredCheckInShowsTheBannerOnce` |
| One profile opening the app answers another profile's check-in | 3 tests |
| Launch/foreground not treated as opening the app | 2 tests |

Milestone 4:

| Breakage | Caught by |
|---|---|
| Switching ends the old timer in its own transaction (not atomic) | 5 tests, incl. `testStopAndStartIsAtomicWhenTheSecondStepFails` |
| Subject/activity kind not checked on start | `testStartRejectsASubjectUsedAsAnActivityAndViceVersa` |
| Category not checked against the profile on start | 2 tests |
| Start doesn't check for a running timer | switch-confirmation tests (the database still refuses the duplicate) |
| Stop can record an end before the start (clock moved back) | `testStopNeverEndsBeforeTheStartEvenIfTheClockWentBack` |
| Double tap on Start opens a "switch" dialog | `testDoubleTapOnStartCreatesOneSessionAndNoDialog` |
| Archived subjects/activities still pre-selected and accepted | 3 tests |
| A failed note save closes the note sheet (note lost) | `testBadNoteKeepsTheSheetOpen` |
| Saving a note moves the end time | 2 tests |

Milestone 3:

| Breakage | Caught by |
|---|---|
| Category lookups no longer scoped to the profile | 2 tests (`CategoryManagementTests`, `CategoriesControllerTests`) |
| Migration v3 keeps the case-sensitive category index | 4 tests (`MigrationV3Tests`, `CategoryManagementTests`) |
| Deleting a category ignores its history | 3 tests |
| Archiving ignores a running timer | 2 tests |
| Deleting a category no longer removes its sub categories | `testDeleteAnUnusedCategoryRemovesItAndItsSubcategories` |
| Reorder accepts partial or foreign lists | 6 tests |
| Restoring keeps the old position instead of going to the end | `testRestorePutsTheCategoryBackAtTheEnd` |
| Archived-name clash reported as a plain duplicate | `testAddCategoryWithTheNameOfAnArchivedOneSaysToRestoreIt` |
| Sub category delete only checks subject use, not activity use | 2 tests |
| "Not now" on the first-subject prompt is not remembered | 2 tests |

Milestone 2:

| Breakage | Caught by |
|---|---|
| Sub category lookup no longer scoped to the profile | `UserIsolationTests.testAskingForAnotherProfilesCategoryIdYieldsNothing` |
| Deleting a profile no longer removes its categories | 2 tests (`UserIsolationTests`, `UserRepositoryTests`) |
| A stale or corrupted remembered profile is no longer forgotten | 3 `CurrentUserStoreTests` |
| Migration v2 (unique names) does nothing | 9 tests across migrations, repository and controller |
| Default categories created outside the creation transaction | `UserRepositoryTests.testCreateIsAtomicWhenSeedingFailsPartWayThrough` and a controller test |

## Milestone 1 (Foundation): gate checklist

- [x] 62 tests pass; coverage above 90%
- [x] `scripts/verify_schema.py` passes
- [x] Every bug found has a regression test (UUID storage format bug, found in M1)
- [ ] Confirm `swift test` passes on your Mac
- [ ] Sign-off: name / date: ______________

### Bug found in M1 (fixed)
UUIDs were stored as 16-byte blobs instead of uppercase text because GRDB 7 expects
`static func databaseUUIDEncodingStrategy(for:)`, not a property. Regression tests:
`RecordTests.testEveryUUIDColumnIsStoredAsUppercaseText`, `testFetchingByUUIDKeyFindsTheRow`.

## Milestone 2 (Users): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Strict isolation between users in every repository method | `UserIsolationTests` (10): separate categories and sub categories per profile; asking for another profile's category id returns nothing; creating, renaming or deleting one profile leaves the other's rows and timestamps untouched; both can run a timer at once. `CategoryRepositoryTests` (7) |
| Creating a user seeds the expected defaults | `UserRepositoryTests`: Study and Workout with colors, icons and order; Lecture, Self-study, Test; Walk, Run, Strength training; no subjects; exact row counts; matches `DefaultData` |
| Creation is all-or-nothing | A real mid-transaction failure (sub category table dropped) leaves zero rows; a duplicate name leaves no partial categories |
| Switching users switches all data | `ActiveUserControllerTests`: after switching, only the new profile's categories are visible |
| Last active user is remembered across relaunch | `CurrentUserStoreTests.testLastActiveProfileIsRememberedAcrossRelaunch` (new database connection to the same file and a new `UserDefaults` instance), plus controller relaunch tests; deleted or corrupted remembered ids are forgotten |
| Names: validation and uniqueness | Empty, whitespace, 40/41 characters, emoji counted as characters, Unicode round trip, case-insensitive duplicates, name freed by deletion; `MigrationV2Tests` for the database rule and the upgrade path from a v1 database |

- [x] All M2 tests pass (154 total), coverage above 90%
- [x] Schema script extended for migration v2 and the upgrade path (39/39)
- [x] Deliberate-breakage checks (5/5 caught)
- [ ] Build the app target in Xcode and walk through `DayLogApp/README.md` ("What to try")
- [ ] Manual device checklist for M2: create two profiles; switch between them; force-quit and reopen (last profile returns); delete a profile; rename with a taken name
- [ ] Confirm `swift test` passes on your Mac
- [ ] Sign-off: name / date: ______________

## Milestone 3 (Categories and sub categories): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Add, rename, archive, reorder | `CategoryManagementTests` (35) and `SubcategoryManagementTests` (26): trimming, 40/41 characters, colors validated and uppercased, new items go last, `updated_at` bumped (and *not* bumped by a no-op archive or restore), restore goes to the end, reorder writes only rows that moved and rejects partial, duplicated, foreign or archived ids |
| Archived items hidden from pickers but present in history | Archived categories and sub categories drop out of the default lists, appear with `includeArchived`, and sessions that use them are byte-for-byte unchanged; archiving a sub category the running timer uses is allowed |
| Uniqueness rules | Case-insensitive within a profile (categories) and within category + kind (sub categories), same name allowed across profiles, kinds and categories; an archived item keeps its name and the error says to restore it; a deleted item frees it. Enforced by the database too (migration v3), with the upgrade path tested in `MigrationV3Tests` and the schema script |
| Seed data per user | M2 tests, plus the first-subject prompt tests (target is the profile's own Study category; per-profile; "Not now" remembered across relaunch) |
| Deleting a category with history is handled safely | Delete is refused with `hasHistory` when any live session (running or ended) uses the category, subject or activity; archive is offered instead. Delete of an unused category soft-deletes its sub categories in the same transaction. Archiving a category with a running timer is refused |
| Isolation | Every write with another profile's id fails with `notFound` (or `reorderMismatch`) and leaves their rows untouched |
| Screens | `CategoriesController` (20 tests) holds all the logic the screens use, including SwiftUI's drag-to-reorder index rules |

- [x] All tests pass (239 total), coverage above 90%
- [x] Schema script extended for migration v3 and its upgrade path (47/47)
- [x] Deliberate-breakage checks (10/10 caught)
- [ ] Build the app in Xcode and walk through `DayLogApp/README.md` ("What to try", milestone 3 part)
- [ ] Sign-off: name / date: ______________

## Milestone 4 (Timer): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Start with and without sub categories | `TimerServiceTests`: subject + activity, only one of them, none ("Start without details") |
| Stop records the exact tap time | End time = clock at Stop; writing a note 100 s later doesn't move it; never before the start if the clock went back |
| Stop-note sheet: add, skip, dismiss, edit later | `TimerControllerTests`: save, skip/dismiss keep the session without a note, a too-long note keeps the sheet open, edit and clear later from Recent |
| One running session enforced | Second start throws `sessionAlreadyRunning`, database index as backstop; two profiles can each run one |
| Starting while running: confirmation, Cancel, atomic confirm | Dialog text ("Stop Study · Calculus (running 45m) and start Workout · Run?"); Cancel changes nothing; confirm ends the old at the moment of the tap and starts the new at the same second; **a database failure on the insert leaves the old session running** (forced with a trigger); a choice archived while the dialog was open fails cleanly |
| Kill-and-relaunch recovery | A real on-disk database reopened with a new connection still has the running session with the right elapsed time; a new controller recovers it |
| Last choices pre-selected | Latest session in that category; archived or deleted items dropped; other profiles and deleted sessions ignored |
| Rapid double tap on Start/Stop creates no duplicates | One session after two Starts (no dialog); second Stop is ignored and keeps the first end time |
| Validation (was known gap 1) | Start refuses another profile's, archived or deleted category; a subject used as an activity and vice versa; a sub category from another category or profile |

- [x] All tests pass (300 total), coverage above 90%
- [x] Deliberate-breakage checks (9/9 caught)
- [ ] XCUITest for start > stop > note and for the switch confirmation (needs Xcode; not written yet)
- [ ] Build the app and run the M4 part of `DayLogApp/README.md`, plus the manual device checks below
- [ ] Sign-off: name / date: ______________

Manual device checks for M4 (on a real iPhone): start a timer, lock the phone for a few minutes, unlock (time is right);
start a timer, force-quit the app, reopen (still running, right time); start a second timer while one runs (Cancel and
Stop and start both behave); turn on Airplane mode (everything still works).

## Milestone 5 (Check-ins): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Only one check-in pending at a time; scheduled on start, cancelled on stop and switch | `CheckInSchedulerTests`: exactly check-in 1 after start, none after stop, the new session's after a switch; repeated syncs schedule nothing extra |
| **Still going** increments the count and schedules the next | Answer moves `checkInsAnswered` to 1, clears the answered notification and schedules check-in 2 at start + 2 x 30 min; tapping the notification itself counts too |
| **Stop** action ends the session | Ends at the moment of the tap (`manual`), clears everything; a stale Stop never stops a newer timer |
| Unanswered rule, boundaries at T and T + interval and one second either side | `CheckInRuleTests`: T - 1, T, T + I - 1, T + I (still running) and T + I + 1 (ended at exactly T with `unanswered_check_in`); days later still ends at T |
| Answering late but inside the window counts | Tap at the window's last second counts; one second later it reports the auto-end |
| Several answered then one ignored | 3 answered, 4th ignored: ends at start + 2 h |
| Reconcile is idempotent and runs on launch, foreground and before reads | Repeat runs change nothing; the controller reconciles on every `load()` (launch and foreground); a cold launch first reads the permission so a missed check-in is never counted as answered |
| Banner shown once | Shown after an auto-end (also one detected in the background), stays until Done, never again after a relaunch, gone when a newer session exists; Edit end time and Add note work from it |
| Reboot or dropped notification rescheduled | A lost future check-in is re-added; a due one the user swiped away is not re-shown |
| Permission-denied path works | No notifications, timers never auto-end, and turning notifications on later never ends a timer retroactively; revoking removes pending ones; the explanation is shown on the first start only while undecided |
| Notification text | "Still studying?" / "Still working out?" / "Still on Music?"; body "Study · Calculus · Lecture: 30m so far."; profile name first when several profiles share the phone |
| No stale notifications after switching users | Every profile's running timer keeps its own check-in; nothing for stopped sessions or deleted profiles; another profile's check-in is never answered by someone else opening the app |

- [x] All tests pass (368 total), coverage above 90%
- [x] Deliberate-breakage checks (12/12 caught)
- [ ] Build in Xcode (new files: `NotificationCenterAdapter.swift`; changed: `DayLogApp`, `HomeView`, `SettingsView`, `TimerViews`)
- [ ] Manual device checks below, on a real iPhone (use Settings > "Check in every minute (testing)" in a debug build)
- [ ] Sign-off: name / date: ______________

Manual device checks for M5: allow notifications on the first start; lock the phone and wait for a check-in; tap
**Still going** from the lock screen and check the next one arrives; tap **Stop** on a later one; ignore one for longer
than its window, open the app, see the banner, use **Edit end time**; deny notifications and check timers run until
stopped and Settings explains how to turn them on; restart the phone with a timer running.

## Milestone 6 (Today screen): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Single session | `testSingleSession`: 9:00 to 10:25 gives 1h 25m in total and for Study |
| Many sessions | Three sessions in two categories: totals per category, profile's category order, sessions newest first; reordered categories follow the new order |
| Running session | Counts up to now; one running across midnight splits between the two days |
| Auto-ended session | Counts only up to its check-in (the controller reconciles an abandoned timer before reading; reading doesn't count as opening the app) |
| Session crossing midnight | Split between the days; a session ending exactly at midnight belongs only to the earlier day; week totals add up |
| DST change days | New York spring-forward day is 23 h, fall-back day 25 h, with totals right on both; a DST week still has 7 days |
| User time zone change | The same sessions seen from Tokyo and from New York land on different days; the Today controller uses the profile's setting, else the phone's |
| Breakdown matches raw data | Subjects and activities summed per category, "No subject"/"No activity" only when some sessions had one, ties sorted by name |
| Screens | `TodayController` (9 tests): today by default, previous/next never past today, error message on a database failure |

- [x] All tests pass, coverage above 90%
- [x] Deliberate-breakage checks (13/13 caught, one after adding a test)
- [ ] Build in Xcode (new: `TodayView.swift`; changed: `HomeView`) and try the M6 list in `DayLogApp/README.md`
- [ ] Sign-off: name / date: ______________

## Milestone 7 (History, editing, search): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Edit start, end, category, subject, activity, note with validation | `SessionEditorTests` (26): end before start, start or end in the future, missing end, a running session's end; kinds and categories checked; another profile's category refused; note trimmed and limited; a no-op save doesn't touch `updated_at` |
| Editing the end time of an auto-ended session | Allowed, and the session stays marked as auto-ended |
| Overlap warnings | Found, adjacent sessions excluded, running sessions count to now, deleted and other profiles' sessions ignored; Session Detail asks first and saves on "Save anyway"; no repeat warning when only the note changes |
| Delete and undo | Soft delete hides it from totals, search and overlaps; undo restores it; a deleted running timer comes back running, or ended at the deletion time if another timer started since; its check-in is cancelled and comes back |
| Auto-ended sessions flagged | `SessionDetailController.wasAutoEnded`; orange bell in History |
| FTS search matches, ignores deleted rows, stays in sync | `NotesSearchTests` (13): prefixes, case, accents, every word must match, operators and punctuation safe, deleted and other profiles never found, index follows note edits from Home and from History, other edits leave no duplicates, hard delete and `rebuild`; upgrade from v3 indexes old notes |
| 10,000 sessions stay fast | `PerformanceTests`: timings above; week totals over the whole history equal a raw SQL sum |
| Screens | `HistoryControllerTests` (16): week by default (Monday start), navigation, day view, profile week start and time zone, search, delete and undo, errors; Session Detail choices keep archived current values and reset on category change |

- [x] All tests pass, coverage above 90%
- [x] Deliberate-breakage checks (21/21 caught)
- [ ] Build in Xcode (new: `HistoryView.swift`, `SessionDetailView.swift`; the chart uses Swift Charts) and try the M7 list
- [ ] Sign-off: name / date: ______________

## Milestone 8 (Polish): gate checklist

| Gate item (from the plan) | Proven by |
|---|---|
| Per-profile preferences | `PreferencesControllerTests` (6): defaults, saving, back-to-default stores nothing, invalid values refused with a message; `CheckInIntervalSettingTests` (4): new timers only, other profile unaffected, debug override wins, broken setting falls back, check-ins and auto-end follow a 15-minute interval |
| CSV export contents verified against the database | `CSVExportTests` (7): every column of every row checked, deleted and other profiles' sessions left out, running session to now, minutes summed equal a SQL sum, RFC 4180 quoting with commas, quotes and line breaks, CRLF, local times in the given time zone, formulas defused, file names |
| Accessibility (VoiceOver labels, Dynamic Type), dark mode, empty states | **Not machine-tested.** Icon-only buttons have labels, rows combine for VoiceOver, all text uses system text styles, colours are semantic (`.primary`, `.secondary`) apart from category colours; Today and History have empty states. Needs the manual pass below |
| Widget and Live Activity (optional) | **Not built** (needs a widget extension target in Xcode) |

- [x] All tests pass, coverage above 90%
- [x] Deliberate-breakage checks (10/10 caught)
- [ ] Build in Xcode (changed: `SettingsView`, `HomeView`, `TimerViews`; app icon in `DayLogApp/AppIcon/`) and try the M8 list
- [ ] Manual pass: VoiceOver on every tab, largest text size, dark mode, open an exported CSV in Numbers
- [ ] Sign-off: name / date: ______________

## Known gaps carried forward

1. **The database itself still accepts a session that points at another profile's category or a subject used as an activity.** Since M4 every app path goes through `TimerService`, which refuses both (tested). A database-level check would need triggers; not planned unless sync (M9) needs it.
2. **Case-insensitive names only fold A to Z** (SQLite's `lower()`), so "Émile" and "émile" can coexist. This now applies to profile, category and sub category names alike.
3. **Upgrading a database that already has case-only duplicate names fails** (safely: nothing is changed, and it is tested), for profiles (v2) and categories (v3). No released app has such data, so no repair step was written.
4. **The first-subject prompt looks for a category named Study.** If you rename Study before adding a subject, the prompt stops showing. Subjects can still be added in Settings > Categories.
5. **The M5 to M8 SwiftUI screens are uncompiled** (M2 to M4 built and ran on the simulator). The likeliest places for a compile error are the Swift Charts scale in `WeekChart`, the `@State` controller in `SessionDetailView`, and the optional-`UUID` picker tags in Session Detail.
6. **Notification code is untested by machine.** `NotificationCenterAdapter` only translates to `UNUserNotificationCenter`; all decisions are in the tested `CheckInScheduler`, but the adapter itself can only be checked on a device.
7. ~~The check-in interval is fixed at 30 minutes.~~ Done in M8: 15, 30, 45 or 60 minutes per profile.
8. **A `VACUUM` would put the notes index out of step** (the sessions table has no integer primary key, so rowids could change). The app never vacuums; `SessionEditor.rebuildSearchIndex()` repairs it (tested).
9. **Session rows on Today show the session's full length**, even for one that started the day before; the totals are clamped to the day.
