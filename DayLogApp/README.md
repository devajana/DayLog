# DayLogApp: the iOS app target (milestones 2 to 8.2)

These SwiftUI files are the user interface. **Up to milestone 4 they compiled and ran on the iPhone 17 Pro simulator
(Prak, 2026-12-18). The milestone 5 to 8.2 files (including the design update and Goals) have not been compiled yet**: they were written on a Linux machine with no
SwiftUI and only syntax-checked. All the logic behind them (the controllers, services and repositories in `DayLogCore`)
is tested; the views are thin and bind to it. Expect a few small compile errors the first time; please send them to me.

## Create the Xcode project (one time, about 3 minutes)

1. Xcode > File > New > Project > **iOS > App**. Product name `DayLog`, Interface **SwiftUI**, Language **Swift**,
   Storage **None**, uncheck "Include Tests". Save it next to the `DayLogCore` folder (not inside it).
2. In the project, set **Minimum Deployments to iOS 17.0**.
3. File > **Add Package Dependencies...** > **Add Local...** > choose the `DayLogCore` folder > Add `DayLogCore` to the `DayLog` target.
4. Delete the template's `DayLogApp.swift` (or `DayLog App.swift`) and `ContentView.swift`.
5. Drag all the `.swift` files from this `DayLogApp` folder (if you already set up the project for milestone 2, replace the
   old files and add the new ones: `CategoriesSettingsView`, `CategoryDetailView`, `CategoryFormView`, `TimerViews`, `NotificationCenterAdapter`, and for M6 to M8
   `HistoryView`, `SessionDetailView`, and for the design update `Theme`, `ChartsView`, and for goals `GoalsView`; **delete `TodayView.swift`**
   from the Xcode project if you added it) into the project (tick "Copy items if needed" and the DayLog target).
6. Run on an iPhone simulator.
7. App icon (M8): open `Assets.xcassets` > `AppIcon` and drag `AppIcon/AppIcon-1024.png` onto the 1024 slot (Xcode 15+
   makes every other size from it).

## What to try

- First launch shows "No profiles yet". Create a profile ("Prak"): you land on Home with the seeded **Study** and **Workout**
  categories and their activities (Lecture, Self-study, Test / Walk, Run, Strength training).
- Settings > **Switch user** returns to the picker. Create a second profile and switch between them; each has its own data.
- Quit the app (swipe it away) and reopen it: it re-enters the last active profile.
- Settings > **Rename...**; try an empty name or a name that is already taken to see the messages.
- Swipe a profile in the picker > **Delete**. Its name becomes available again.

### Milestone 3: categories, subjects and activities

- Home shows an **Add your first subject** card. Add "Calculus": it appears under Study and the card goes away. On a second
  profile, tap **Not now** instead: the card stays gone after relaunching, and the first profile is unaffected.
- Settings > **Categories**: add a category (pick a name, color and icon). It appears last, on Home too.
- Tap **Edit** and drag categories into a new order; check Home follows it, and that it survives a relaunch.
- Try adding "study" or "WORKOUT": you should get a clear "already exists" message.
- Swipe a category > **Archive**: it disappears from Home and shows under Archived. **Restore** brings it back at the end.
  Then add a new category with the archived one's name: the message should say to restore it.
- Open Study: add subjects and activities, tap one to rename it, drag to reorder in Edit mode, swipe to archive or delete,
  and restore from the Archived section.
- Delete only appears for items with no logged time. Timers arrive in milestone 4, so for now everything can be deleted;
  the "can't delete, archive instead" rule is covered by the automated tests.

### Milestone 4: the timer

- Home lists your categories with a play button. Tap Study: the start sheet shows your subjects and activities. Pick
  Calculus and Lecture, tap **Start**. The running card shows "Study" with "Calculus · Lecture" and a clock that counts up.
- Tap **Stop**: a note sheet opens. Type a note and Save. The session appears under Recent with its note and duration.
- Start Study again: Calculus and Lecture are pre-selected. Try **Start without details** too.
- With a timer running, tap Workout and Start: a dialog asks "Stop Study ... (running Xm) and start Workout ...?".
  **Cancel** keeps Study running. Do it again and choose **Stop and start**: Workout runs, and a note sheet opens for Study.
- Tap Stop and swipe the note sheet away: the session is still in Recent, without a note. Tap it to add a note later.
- Double-tap Start and Stop quickly: you should never get two sessions.
- Force-quit the app with a timer running and reopen it: the timer is still running and shows the right time.
- On a second profile, nothing from the first profile's timer shows up.

### Milestone 5: check-ins

Tip: in a debug build, Settings > Check-ins > **Check in every minute (testing)** makes new timers check in every minute,
so a check-in window is 1 minute too. Turn it on before starting the timer.

- Start a timer: the first time, a sheet explains check-ins. Tap **Turn on check-ins** and allow notifications.
- Lock the phone (or go to the Home Screen) and wait for "Still studying?". Long-press it: **Still going** and **Stop**.
  Tap Still going: the next one arrives one interval later. On a later one tap Stop: the timer stops at that moment.
- Start a timer and ignore the check-in for longer than one interval, then open the app: the timer has stopped at the
  check-in time, and a "Timer stopped" banner offers **Edit end time** and **Add note**. Tap Done: it doesn't come back.
- Start a timer, open the app while a check-in is showing: that counts as an answer (no auto-end).
- Settings > Check-ins shows On / Off. Turn notifications off in iOS Settings: the app says so, and timers run until
  you stop them.
- Two profiles with timers running at once each get their own check-ins, with the profile name in the text.

### Milestone 6: Today

- The **Today** tab shows today's total, one section per category in your category order (e.g. "Study 1h 25m") with its
  subjects and activities underneath (largest first; "No subject" when some sessions had none), and every session with
  its note.
- With a timer running, the total keeps going up (it refreshes every 30 seconds and when you come back to the app).
- Use the arrows to go to earlier days; the right arrow stops at today. **Today** jumps back.
- A session that ran past midnight counts on both days, split at midnight.

### Milestone 7: History

- The **History** tab opens on this week: a bar chart per day (one colour per category), a row per day, and week totals
  per category. **Week / Day** switches the view; arrows move between weeks or days and stop at the current one.
  Tap a day row to open that day.
- In Day view (or search results) tap a session to open **Session Detail**: change the start, end, category, subject,
  activity or note and tap **Save**. Try an end before the start or in the future: a message explains, nothing is saved.
  Move a session so it overlaps another: "Overlaps other sessions" offers **Save anyway**.
- A running session shows "Still running" instead of an end; you can still correct its start.
- Sessions that ended at an unanswered check-in have an orange bell; Session Detail explains it.
- Swipe a session > **Delete** (or Delete session in Session Detail): an **Undo** row appears at the top of History.
- Pull down to show the search field, type part of a word from a note ("calc" finds "Calculus", "cafe" finds "Café").

### Milestone 8: Settings and export

- Settings > Check-ins > **Ask every**: 15, 30, 45 or 60 minutes, per profile. It applies to timers started afterwards.
  (The debug 1-minute toggle still wins while it is on.)
- Settings > Days and weeks: **Week starts on** changes History's weeks; turn off **Use the phone's time zone** to pick
  one (Today and History then use it).
- Settings > Your data > **Export sessions as CSV**, then **Share**: save to Files or AirDrop it and open it in Numbers.
  Times are local, notes keep their commas and line breaks.
- Polish to check by eye: Settings > Accessibility > Larger Text at the biggest size; dark mode (Control Center);
  VoiceOver on Home, Today and History (buttons should read "Start Study", "Previous day", and so on).

### Design update (screens from "Daily Logger Screens")

- **Today** tab: the date, "Today", a Logged today card with a coloured bar, and big Study / Workout cards.
- Tap **Study**: the sheet shows activity tiles (Lecture, Self-study, Test), subject chips and **+ Add subject**,
  and **Start timer** at the bottom. Starting opens the full-screen timer (ring to the next check-in). Swipe down or tap
  the chevron to go back to Today; the running timer shows as a bar there.
- **Stop session**: "Session complete" with the length, an optional note, **Save session** or **Discard**.
- **History**: tap days in the week strip (arrows move a week), tap a session to edit it, long-press to delete,
  **+ Add a manual entry** for a session you forgot to time.
- **Charts**: Day / Week / Month, hours per day by category, totals with session counts, and the best day.
- Profiles created before this update keep their old category colours; change them in Settings > Categories
  (Study #3340C4, Workout #E8742F match the designs).

### Goals

- The new **Goals** tab (between History and Charts): tap **+** for New goal. Pick Study, leave Sub-category on Any,
  Time spent, 10 hours, Weekly, Renew on: the summary reads "Study 10 hours every week". **Save goal**.
- Back on **Today** a Goals card shows a ring per active goal. Start a Study timer: the start sheet lists
  "Counts toward Study, 10 h a week" with this week's progress, and the running timer shows the goal too.
- Stop it: Session complete shows "Goal progress: +42m, now 7h 2m of 10h".
- Long-press a goal to Pause, Archive or Delete it; paused and archived goals move to the Paused and Past tabs.
  Tap a goal to edit it (a new target applies from now; earlier weeks keep the old one).
- Turn **Renew every week** off to make a one-off goal with an Until date ("One-off goal, 3 weeks left").
- A Workout goal in Sessions counts sessions of 10 minutes or more.

## Everything still to check on a Mac (milestones 1 to 8.2)

1. `cd DayLogCore && swift test`: 526 tests should pass. Optionally `python3 scripts/verify_schema.py` (67/67).
2. Build the app (steps above). Up to M4 it built and ran on the simulator unchanged; M5 to M8 files are new or changed
   (`NotificationCenterAdapter`, `HistoryView`, `SessionDetailView`, `HomeView`, `SettingsView`, `TimerViews`,
   `Theme`, `ChartsView`, `GoalsView`). Send me any compile errors.
3. Walk through "What to try" for milestones 2 to 8 above (check-ins work on the simulator too, using the 1-minute setting).
4. On a real iPhone: lock the phone with a timer running and unlock; force-quit and reopen; switch timers; Airplane mode;
   answer check-ins from the lock screen; ignore one; restart the phone with a timer running; change the phone's time
   zone and look at Today; export a CSV and open it in Numbers.
5. Accessibility pass: VoiceOver, the largest text size, dark mode.
6. Write the XCUITests for start > stop > note and the switch dialog (I can draft them once the project builds).
7. Sign off each milestone in `TESTING.md`.
