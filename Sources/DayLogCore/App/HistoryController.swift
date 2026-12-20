import Foundation
import Observation

/// The History screen: browse by week (with a chart) or by day, search notes, and delete with undo.
@MainActor
@Observable
public final class HistoryController {
    public enum Mode: String, CaseIterable, Identifiable {
        case week, day
        public var id: String { rawValue }
        public var title: String { self == .week ? "Week" : "Day" }
    }

    public let userId: UUID
    public private(set) var mode: Mode = .week
    /// Any instant inside the week or day being shown.
    public private(set) var anchor: Int64
    public private(set) var week: WeekSummary?
    public private(set) var day: DaySummary?
    public private(set) var searchText = ""
    public private(set) var searchResults: [SessionDetails] = []
    /// The last deleted session, while its Undo is offered.
    public private(set) var recentlyDeleted: SessionDetails?
    public var errorMessage: String?
    /// The last check-in sync started after a change (tests await it).
    public private(set) var syncTask: Task<Void, Never>?

    private let summaries: SummaryService
    private let editor: SessionEditor
    private let timer: TimerService
    private let users: UserRepository
    private let clock: AppClock
    private let checkIns: CheckInScheduler?
    private let fallbackTimeZone: TimeZone

    public init(
        userId: UUID, summaries: SummaryService, editor: SessionEditor, timer: TimerService, users: UserRepository,
        clock: AppClock, checkIns: CheckInScheduler? = nil, fallbackTimeZone: TimeZone = .current
    ) {
        self.userId = userId
        self.summaries = summaries
        self.editor = editor
        self.timer = timer
        self.users = users
        self.clock = clock
        self.checkIns = checkIns
        self.fallbackTimeZone = fallbackTimeZone
        self.anchor = clock.now()
    }

    private var settings: UserSettings {
        ((try? users.find(id: userId)) ?? nil)?.preferences ?? UserSettings()
    }

    public var timeZone: TimeZone { settings.timeZone(fallback: fallbackTimeZone) }
    public var weekStartsOn: Int { settings.effectiveWeekStart }

    /// True when the week or day shown contains now (Next is disabled).
    public var isCurrent: Bool {
        let now = clock.now()
        let range = period(containing: anchor)
        return range.start <= now && now < range.end
    }

    /// True when the search box has something to search for.
    public var isSearching: Bool { SessionEditor.matchExpression(searchText) != nil }

    // MARK: Loading

    @discardableResult
    public func load() -> Bool {
        do {
            if let checkIns, checkIns.permissionLoaded {
                try timer.reconcile(userId: userId, userIsOpeningApp: false, checkInsEnabled: checkIns.checkInsEnabled)
            }
            switch mode {
            case .week:
                week = try summaries.week(for: userId, containing: anchor, timeZone: timeZone, weekStartsOn: weekStartsOn)
            case .day:
                day = try summaries.day(for: userId, containing: anchor, timeZone: timeZone)
            }
            if isSearching {
                searchResults = try editor.search(userId: userId, query: searchText)
            }
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your history."
            return false
        }
    }

    // MARK: Navigation

    public func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        load()
    }

    public func showPrevious() {
        anchor = step(-1)
        load()
    }

    /// Never goes past the current week or day.
    public func showNext() {
        guard !isCurrent else { return }
        anchor = min(step(1), clock.now())
        load()
    }

    public func showCurrent() {
        anchor = clock.now()
        load()
    }

    /// The day strip: the start of each day of the week containing the shown day (or week).
    public var stripDays: [Int64] {
        let week = SummaryService.weekRange(containing: anchor, timeZone: timeZone, weekStartsOn: weekStartsOn)
        var days: [Int64] = []
        var start = week.start
        while start < week.end {
            days.append(start)
            start = SummaryService.dayStart(offset: 1, from: start, timeZone: timeZone)
        }
        return days
    }

    /// Start of the day being shown (day mode) or containing the anchor.
    public var selectedDayStart: Int64 {
        SummaryService.dayRange(containing: anchor, timeZone: timeZone).start
    }

    /// True for days after today (shown greyed out in the strip, not selectable).
    public func isFuture(_ dayStart: Int64) -> Bool {
        dayStart > SummaryService.dayRange(containing: clock.now(), timeZone: timeZone).start
    }

    /// True when the strip shows the current week (Next week is disabled).
    public var isCurrentWeek: Bool {
        let week = SummaryService.weekRange(containing: anchor, timeZone: timeZone, weekStartsOn: weekStartsOn)
        let now = clock.now()
        return week.start <= now && now < week.end
    }

    /// Moves the strip a week back or forward, keeping the weekday (never past today).
    public func shiftWeek(by weeks: Int) {
        let target = SummaryService.dayStart(offset: 7 * weeks, from: anchor, timeZone: timeZone)
        anchor = min(target, clock.now())
        load()
    }

    /// Opens one day of the week (tapping a bar or a day row).
    public func openDay(containing instant: Int64) {
        anchor = min(instant, clock.now())
        mode = .day
        load()
    }

    // MARK: Search

    public func updateSearch(_ text: String) {
        searchText = text
        guard isSearching else {
            searchResults = []
            return
        }
        do {
            searchResults = try editor.search(userId: userId, query: text)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't search your notes."
        }
    }

    // MARK: Delete and undo

    @discardableResult
    public func delete(_ sessionId: UUID) -> Bool {
        do {
            let details = try editor.session(userId: userId, id: sessionId)
            try editor.delete(userId: userId, sessionId: sessionId)
            recentlyDeleted = details
            afterChange()
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't delete that session."
            return false
        }
    }

    @discardableResult
    public func undoDelete() -> Bool {
        guard let deleted = recentlyDeleted else { return false }
        do {
            try editor.restore(userId: userId, sessionId: deleted.id)
            recentlyDeleted = nil
            afterChange()
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't restore that session."
            return false
        }
    }

    public func dismissUndo() {
        recentlyDeleted = nil
    }

    // MARK: Helpers

    /// Reloads and brings the check-in notifications in line (a deleted running timer stops its check-ins).
    public func afterChange() {
        load()
        if let checkIns {
            syncTask = Task { await checkIns.sync() }
        }
    }

    private func period(containing instant: Int64) -> (start: Int64, end: Int64) {
        switch mode {
        case .week: return SummaryService.weekRange(containing: instant, timeZone: timeZone, weekStartsOn: weekStartsOn)
        case .day: return SummaryService.dayRange(containing: instant, timeZone: timeZone)
        }
    }

    private func step(_ direction: Int) -> Int64 {
        SummaryService.dayStart(offset: direction * (mode == .week ? 7 : 1), from: period(containing: anchor).start, timeZone: timeZone)
    }
}

/// Session Detail: edit one session's times, category, subject, activity and note; delete it.
@MainActor
@Observable
public final class SessionDetailController {
    public let userId: UUID
    public private(set) var details: SessionDetails
    public var draft: SessionEdit
    /// Sessions the draft overlaps, while the screen asks "Save anyway?".
    public private(set) var overlapWarning: [SessionDetails] = []
    public var errorMessage: String?

    private let editor: SessionEditor
    private let categories: CategoryRepository
    private let clock: AppClock

    public init(userId: UUID, details: SessionDetails, editor: SessionEditor, categories: CategoryRepository, clock: AppClock) {
        self.userId = userId
        self.details = details
        self.draft = SessionEdit(details.session)
        self.editor = editor
        self.categories = categories
        self.clock = clock
    }

    public var isRunning: Bool { details.session.isRunning }
    public var wasAutoEnded: Bool { details.session.endReason == .unansweredCheckIn }
    public var hasChanges: Bool { draft != SessionEdit(details.session) }
    public var now: Int64 { clock.now() }

    // MARK: Choices

    /// Active categories, plus the session's own category if it has been archived since.
    public var categoryChoices: [Category] {
        let all = (try? categories.categories(for: userId, includeArchived: true)) ?? []
        return all.filter { $0.archivedAt == nil || $0.id == details.session.categoryId }
    }

    /// Active subjects or activities of the draft's category, plus the session's own one if archived since.
    public func choices(_ kind: SubcategoryKind) -> [Subcategory] {
        let all = (try? categories.subcategories(for: userId, categoryId: draft.categoryId, kind: kind, includeArchived: true)) ?? []
        let current = kind == .subject ? details.session.subjectId : details.session.activityId
        return all.filter { $0.archivedAt == nil || $0.id == current }
    }

    /// Picking another category clears the subject and activity (they belong to the old category).
    public func selectCategory(_ id: UUID) {
        guard id != draft.categoryId else { return }
        draft.categoryId = id
        if id == details.session.categoryId {
            draft.subjectId = details.session.subjectId
            draft.activityId = details.session.activityId
        } else {
            draft.subjectId = nil
            draft.activityId = nil
        }
    }

    // MARK: Saving

    /// Saves the draft. If it overlaps other sessions and `confirmOverlap` is false, nothing is saved and
    /// `overlapWarning` lists them; call again with `confirmOverlap: true` to save anyway.
    @discardableResult
    public func save(confirmOverlap: Bool = false) -> Bool {
        do {
            if !confirmOverlap {
                let overlaps = try editor.overlaps(userId: userId, start: draft.startAt, end: draft.endAt, excluding: details.id)
                let timesChanged = draft.startAt != details.session.startAt || draft.endAt != details.session.endAt
                if timesChanged && !overlaps.isEmpty {
                    overlapWarning = overlaps
                    return false
                }
            }
            try editor.save(userId: userId, sessionId: details.id, draft)
            details = try editor.session(userId: userId, id: details.id)
            draft = SessionEdit(details.session)
            overlapWarning = []
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't save your changes."
            return false
        }
    }

    public func cancelOverlapWarning() {
        overlapWarning = []
    }

    public func discardChanges() {
        draft = SessionEdit(details.session)
        overlapWarning = []
        errorMessage = nil
    }
}
