import Foundation
import Observation

/// The start sheet: one category, its active subjects and activities, and the current picks.
public struct StartDraft: Equatable, Identifiable {
    public let category: Category
    public let subjects: [Subcategory]
    public let activities: [Subcategory]
    public var subjectId: UUID?
    public var activityId: UUID?

    public var id: UUID { category.id }

    public var request: StartRequest {
        StartRequest(categoryId: category.id, subjectId: subjectId, activityId: activityId)
    }
}

/// "Stop X and start Y?" waiting for the user's answer.
public struct PendingSwitch: Equatable {
    public let current: SessionDetails
    public let request: StartRequest
    /// e.g. "Stop Study · Calculus (running 45m) and start Workout · Run?"
    public let message: String
}

/// Everything the timer screens need for the signed-in profile. Views only bind to this; it is unit-tested.
/// Errors never throw out of here: they become `errorMessage`.
@MainActor
@Observable
public final class TimerController {
    public let userId: UUID
    /// The running session, recovered from the database on `load()`.
    public private(set) var running: SessionDetails?
    /// Latest sessions, newest first (for editing notes later).
    public private(set) var recent: [SessionDetails] = []
    /// Non-nil while the start sheet is open.
    public var draft: StartDraft?
    /// Non-nil while the switch confirmation is showing.
    public private(set) var pendingSwitch: PendingSwitch?
    /// The session that was just stopped: the "Add a note" sheet is showing for it.
    public private(set) var justStopped: SessionDetails?
    /// The latest session, if it was ended by an unanswered check-in and the banner wasn't dismissed yet.
    public private(set) var autoEnded: SessionDetails?
    /// True after the first timer starts while notification permission was never asked: show the explanation.
    public private(set) var needsPermissionExplanation = false
    /// The latest background notification sync (tests await it).
    public private(set) var syncTask: Task<Void, Never>?
    public var errorMessage: String?

    private let timer: TimerService
    private let categories: CategoryRepository
    private let clock: AppClock
    private let recentLimit: Int
    private let checkIns: CheckInScheduler?
    private let store: KeyValueStore
    private let editor: SessionEditor?
    private let goals: GoalService?

    public static func autoEndSeenKey(for userId: UUID) -> String {
        "daylog.autoEndSeen.\(userId.uuidString)"
    }

    public init(
        userId: UUID, timer: TimerService, categories: CategoryRepository, clock: AppClock,
        checkIns: CheckInScheduler? = nil, store: KeyValueStore = InMemoryKeyValueStore(), recentLimit: Int = 20,
        editor: SessionEditor? = nil, goals: GoalService? = nil
    ) {
        self.editor = editor
        self.goals = goals
        self.userId = userId
        self.timer = timer
        self.categories = categories
        self.clock = clock
        self.checkIns = checkIns
        self.store = store
        self.recentLimit = recentLimit
    }

    // MARK: Reading

    /// Call on launch and when the app returns to the foreground: applies the check-in rules (opening the app answers
    /// a due check-in; an expired one ends the session), recovers the running timer, and resyncs notifications.
    @discardableResult
    public func load() -> Bool {
        if let checkIns, !checkIns.permissionLoaded {
            // First launch moment: show what's stored, read the permission, then apply the rules.
            let ok = perform {}
            syncTask = Task {
                await checkIns.refreshPermission()
                self.load()
            }
            return ok
        }
        let ok = perform {
            try timer.reconcile(userId: userId, userIsOpeningApp: true, checkInsEnabled: checkIns?.checkInsEnabled ?? false)
        }
        scheduleSync()
        return ok
    }

    /// Re-reads the database without treating it as the user opening the app (after a notification answer).
    @discardableResult
    public func refresh() -> Bool {
        perform {}
    }

    /// Seconds the running timer has run, computed from its stored start (so it is right after backgrounding).
    public var elapsed: Int64? {
        running.map { $0.session.duration(now: clock.now()) }
    }

    // MARK: Start

    /// Opens the start sheet for a category, with the last subject and activity used there pre-selected.
    @discardableResult
    public func beginStart(categoryId: UUID) -> Bool {
        perform {
            guard let category = try categories.categories(for: userId).first(where: { $0.id == categoryId }) else {
                throw TimerError.categoryUnavailable
            }
            let subs = try categories.subcategories(for: userId, categoryId: categoryId)
            let last = try timer.lastChoices(for: userId, categoryId: categoryId)
            draft = StartDraft(
                category: category,
                subjects: subs.filter { $0.kind == .subject },
                activities: subs.filter { $0.kind == .activity },
                subjectId: last.subjectId,
                activityId: last.activityId
            )
        }
    }

    /// "+ Add subject" on the start sheet: adds a subject to the sheet's category and selects it.
    @discardableResult
    public func addSubjectToDraft(name: String) -> Bool {
        guard let current = draft else { return false }
        return perform {
            let subject = try categories.addSubcategory(userId: userId, categoryId: current.category.id, kind: .subject, name: name)
            let subs = try categories.subcategories(for: userId, categoryId: current.category.id)
            draft = StartDraft(
                category: current.category,
                subjects: subs.filter { $0.kind == .subject },
                activities: subs.filter { $0.kind == .activity },
                subjectId: subject.id,
                activityId: current.activityId
            )
        }
    }

    /// Start from the sheet's picks.
    @discardableResult
    public func startDraft() -> Bool {
        guard let draft else { return false }
        return start(draft.request)
    }

    /// "Start without details".
    @discardableResult
    public func startWithoutDetails() -> Bool {
        guard let draft else { return false }
        return start(StartRequest(categoryId: draft.category.id))
    }

    /// Starts now, or asks first if another timer is running.
    /// Asking to start exactly what is already running (a double tap) does nothing.
    @discardableResult
    public func start(_ request: StartRequest) -> Bool {
        perform {
            do {
                try timer.start(userId: userId, request)
                draft = nil
                timerChanged(startedNew: true)
            } catch TimerError.sessionAlreadyRunning(let current) {
                draft = nil
                if request.matches(current) { return }
                let details = try timer.details(for: current)
                let newTitle = try title(for: request)
                pendingSwitch = PendingSwitch(
                    current: details, request: request,
                    message: "Stop \(details.title) (running \(TimeFormat.short(current.duration(now: clock.now())))) and start \(newTitle)?"
                )
            }
        }
    }

    /// "Stop and start": ends the running session at this moment and starts the new one, atomically.
    /// The note sheet then opens for the session that was stopped.
    @discardableResult
    public func confirmSwitch() -> Bool {
        guard let pending = pendingSwitch else { return false }
        pendingSwitch = nil
        return perform {
            let result = try timer.stopAndStart(userId: userId, pending.request)
            if let stopped = result.stopped {
                justStopped = try timer.details(for: stopped)
            }
            timerChanged(startedNew: true)
        }
    }

    /// "Cancel": nothing changes.
    public func cancelSwitch() {
        pendingSwitch = nil
    }

    // MARK: Stop and notes

    /// "Discard" on the Session complete sheet: deletes the session that was just stopped.
    @discardableResult
    public func discardJustStopped() -> Bool {
        guard let stopped = justStopped, let editor else { return false }
        return perform {
            try editor.delete(userId: userId, sessionId: stopped.id)
            justStopped = nil
        }
    }

    /// Records the end time now, then shows the note sheet. A second tap (nothing running) is ignored.
    @discardableResult
    public func stop() -> Bool {
        perform {
            do {
                let stopped = try timer.stop(userId: userId)
                justStopped = try timer.details(for: stopped)
                timerChanged(startedNew: false)
            } catch TimerError.notRunning {
                // Already stopped (double tap, or stopped elsewhere): nothing to do.
            }
        }
    }

    /// "Save" on the note sheet. Blank text saves no note.
    @discardableResult
    public func saveNote(_ text: String) -> Bool {
        guard let stopped = justStopped else { return false }
        let ok = perform { try timer.setNote(userId: userId, sessionId: stopped.session.id, note: text) }
        if ok { justStopped = nil }
        return ok
    }

    /// "Skip", or the sheet was swiped away: the session is already saved, without a note.
    public func skipNote() {
        justStopped = nil
    }

    /// Adds, edits or clears the note of any of the profile's sessions later.
    @discardableResult
    public func editNote(sessionId: UUID, text: String) -> Bool {
        perform { try timer.setNote(userId: userId, sessionId: sessionId, note: text) }
    }

    // MARK: Goals

    /// Start sheet: "Counts toward" the active goals matching the sheet's choices, with their progress now.
    public var draftGoals: [GoalImpact] {
        guard let draft, let goals else { return [] }
        return (try? goals.counting(
            userId: userId, categoryId: draft.category.id, subjectId: draft.subjectId, activityId: draft.activityId
        )) ?? []
    }

    /// Running timer: the goals it is counting toward, with the running time included.
    public var runningGoals: [GoalImpact] {
        guard let running, let goals else { return [] }
        return (try? goals.impact(of: running.session)) ?? []
    }

    /// Session complete sheet: what the session just stopped added to each goal ("+42m, now 7h 2m of 10h").
    public var stoppedGoals: [GoalImpact] {
        guard let justStopped, let goals else { return [] }
        return (try? goals.impact(of: justStopped.session)) ?? []
    }

    // MARK: Auto-end banner and notifications

    /// "Done" on the banner: it doesn't come back for this session.
    public func dismissAutoEndBanner() {
        if let id = autoEnded?.session.id {
            store.setString(id.uuidString, forKey: Self.autoEndSeenKey(for: userId))
        }
        autoEnded = nil
    }

    /// "Edit end time": between the start and now, for an ended session.
    @discardableResult
    public func editEndTime(sessionId: UUID, endAt: Int64) -> Bool {
        perform { try timer.setEndTime(userId: userId, sessionId: sessionId, endAt: endAt) }
    }

    /// "Turn on check-ins" on the explanation: shows the iOS prompt, then schedules the first check-in.
    public func requestNotificationPermission() async {
        needsPermissionExplanation = false
        guard let checkIns else { return }
        await checkIns.requestPermissionIfNeeded()
        await checkIns.sync()
    }

    /// "Not now" on the explanation. It is offered again the next time a timer starts.
    public func declineNotificationPermission() {
        needsPermissionExplanation = false
    }

    // MARK: Helpers

    private func timerChanged(startedNew: Bool) {
        if startedNew, checkIns?.permission == .notDetermined {
            needsPermissionExplanation = true
        }
        scheduleSync()
    }

    private func scheduleSync() {
        guard let checkIns else { return }
        syncTask = Task { await checkIns.sync() }
    }

    private func title(for request: StartRequest) throws -> String {
        let category = try categories.categories(for: userId).first { $0.id == request.categoryId }
        let subs = try categories.subcategories(for: userId, categoryId: request.categoryId)
        let names = [request.subjectId, request.activityId].compactMap { id in subs.first { $0.id == id }?.name }
        return ([category?.name ?? "this"] + names).joined(separator: " \u{00B7} ")
    }

    private func reload() throws {
        running = try timer.runningSession(for: userId).map { try timer.details(for: $0) }
        recent = try timer.recentSessions(for: userId, limit: recentLimit).map { try timer.details(for: $0) }
        let seen = store.string(forKey: Self.autoEndSeenKey(for: userId))
        if let latest = recent.first, latest.session.endReason == .unansweredCheckIn, latest.session.id.uuidString != seen {
            autoEnded = latest
        } else {
            autoEnded = nil
        }
    }

    /// Runs `work`, then reloads (also after a failure, so the screen never shows stale data).
    private func perform(_ work: () throws -> Void) -> Bool {
        var failure: Error?
        do { try work() } catch { failure = error }
        do { try reload() } catch { failure = failure ?? error }
        if let failure {
            errorMessage = (failure as? LocalizedError)?.errorDescription ?? "Something went wrong. Please try again."
            return false
        }
        errorMessage = nil
        return true
    }
}
