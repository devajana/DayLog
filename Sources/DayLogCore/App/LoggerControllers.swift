import Foundation
import Observation

/// "+ Add a manual entry": a finished session typed in after the fact.
@MainActor
@Observable
public final class ManualEntryController {
    public let userId: UUID
    public var draft: SessionEdit
    /// Sessions the entry overlaps, while the screen asks "Save anyway?".
    public private(set) var overlapWarning: [SessionDetails] = []
    public var errorMessage: String?
    public private(set) var saved: Session?

    private let editor: SessionEditor
    private let categories: CategoryRepository
    private let clock: AppClock

    /// Starts as one hour ending now (or ending at the end of `day` if that day is in the past) in the first category.
    public init(userId: UUID, editor: SessionEditor, categories: CategoryRepository, clock: AppClock,
                day: (start: Int64, end: Int64)? = nil) {
        self.userId = userId
        self.editor = editor
        self.categories = categories
        self.clock = clock
        let now = clock.now()
        let end = min(now, day.map { $0.start + 18 * 3_600 } ?? now)
        let first = (try? categories.categories(for: userId))?.first
        self.draft = SessionEdit(categoryId: first?.id ?? UUID(), startAt: end - 3_600, endAt: end)
    }

    public var now: Int64 { clock.now() }

    public var categoryChoices: [Category] { (try? categories.categories(for: userId)) ?? [] }

    public func choices(_ kind: SubcategoryKind) -> [Subcategory] {
        (try? categories.subcategories(for: userId, categoryId: draft.categoryId, kind: kind)) ?? []
    }

    public func selectCategory(_ id: UUID) {
        guard id != draft.categoryId else { return }
        draft.categoryId = id
        draft.subjectId = nil
        draft.activityId = nil
    }

    /// Saves, or lists overlaps first unless `confirmOverlap`.
    @discardableResult
    public func save(confirmOverlap: Bool = false) -> Bool {
        do {
            if !confirmOverlap {
                let overlaps = try editor.overlaps(userId: userId, start: draft.startAt, end: draft.endAt ?? draft.startAt)
                if !overlaps.isEmpty {
                    overlapWarning = overlaps
                    return false
                }
            }
            saved = try editor.addManual(userId: userId, draft)
            overlapWarning = []
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't add that session."
            return false
        }
    }

    public func cancelOverlapWarning() {
        overlapWarning = []
    }
}

/// The Charts tab: hours per day for a day, week or month, totals per category, and the best day.
@MainActor
@Observable
public final class ChartsController {
    public enum Period: String, CaseIterable, Identifiable {
        case day, week, month
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
    }

    public let userId: UUID
    public private(set) var period: Period = .week
    public private(set) var anchor: Int64
    public private(set) var summary: PeriodSummary?
    public var errorMessage: String?

    private let summaries: SummaryService
    private let users: UserRepository
    private let clock: AppClock
    private let fallbackTimeZone: TimeZone

    public init(userId: UUID, summaries: SummaryService, users: UserRepository, clock: AppClock,
                fallbackTimeZone: TimeZone = .current) {
        self.userId = userId
        self.summaries = summaries
        self.users = users
        self.clock = clock
        self.fallbackTimeZone = fallbackTimeZone
        self.anchor = clock.now()
    }

    private var settings: UserSettings { ((try? users.find(id: userId)) ?? nil)?.preferences ?? UserSettings() }
    public var timeZone: TimeZone { settings.timeZone(fallback: fallbackTimeZone) }

    public var range: (start: Int64, end: Int64) {
        switch period {
        case .day: return SummaryService.dayRange(containing: anchor, timeZone: timeZone)
        case .week: return SummaryService.weekRange(containing: anchor, timeZone: timeZone, weekStartsOn: settings.effectiveWeekStart)
        case .month: return SummaryService.monthRange(containing: anchor, timeZone: timeZone)
        }
    }

    public var isCurrent: Bool {
        let now = clock.now()
        let r = range
        return r.start <= now && now < r.end
    }

    @discardableResult
    public func load() -> Bool {
        do {
            switch period {
            case .day:
                let day = try summaries.day(for: userId, containing: anchor, timeZone: timeZone)
                summary = PeriodSummary(start: day.start, end: day.end, days: [day], total: day.total, categories: day.categories)
            case .week:
                summary = try summaries.week(for: userId, containing: anchor, timeZone: timeZone, weekStartsOn: settings.effectiveWeekStart)
            case .month:
                summary = try summaries.month(for: userId, containing: anchor, timeZone: timeZone)
            }
            errorMessage = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your charts."
            return false
        }
    }

    public func setPeriod(_ period: Period) {
        guard period != self.period else { return }
        self.period = period
        load()
    }

    public func showPrevious() {
        anchor = step(-1)
        load()
    }

    /// Never goes past the current period.
    public func showNext() {
        guard !isCurrent else { return }
        anchor = min(step(1), clock.now())
        load()
    }

    public func showCurrent() {
        anchor = clock.now()
        load()
    }

    private func step(_ direction: Int) -> Int64 {
        let start = range.start
        switch period {
        case .day: return SummaryService.dayStart(offset: direction, from: start, timeZone: timeZone)
        case .week: return SummaryService.dayStart(offset: 7 * direction, from: start, timeZone: timeZone)
        case .month:
            var calendar = SummaryService.calendar(timeZone)
            calendar.timeZone = timeZone
            let date = calendar.date(byAdding: .month, value: direction, to: Date(timeIntervalSince1970: TimeInterval(start)))!
            return Int64(date.timeIntervalSince1970)
        }
    }
}
