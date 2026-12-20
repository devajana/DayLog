import Foundation

/// How goals are written on the Goals, New goal, start and stop screens.
public enum GoalText {
    /// "10 h", "1.5 h", "45 min" (a time target written short).
    public static func shortTarget(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return hours(minutes) + " h"
    }

    /// "10 hours", "1 hour", "1.5 hours", "45 minutes", "4 sessions", "1 session".
    public static func amount(_ metric: GoalMetric, _ target: Int) -> String {
        switch metric {
        case .minutes:
            if target < 60 { return target == 1 ? "1 minute" : "\(target) minutes" }
            return hours(target) + (target == 60 ? " hour" : " hours")
        case .sessions:
            return target == 1 ? "1 session" : "\(target) sessions"
        }
    }

    /// "10 h a week", "4 sessions a week", "45 min a day".
    public static func target(_ goal: Goal) -> String {
        let amount = goal.metric == .minutes ? shortTarget(minutes: goal.target) : self.amount(.sessions, goal.target)
        return "\(amount) a \(goal.period.noun)"
    }

    /// "Study, 10 h a week"
    public static func title(_ goal: Goal, name: String) -> String {
        "\(name), \(target(goal))"
    }

    /// "7h 2m of 10h" or "3 of 4 sessions".
    public static func progress(_ progress: GoalProgress) -> String {
        switch progress.goal.metric {
        case .minutes:
            return "\(TimeFormat.short(progress.value)) of \(TimeFormat.short(progress.target))"
        case .sessions:
            return "\(progress.value) of \(amount(.sessions, Int(progress.target)))"
        }
    }

    /// "Repeats weekly" or "Until Feb 10" (the last day of a one-off goal).
    public static func schedule(_ goal: Goal, timeZone: TimeZone) -> String {
        guard !goal.repeats, let end = goal.endAt else { return "Repeats \(goal.period.rawValue)" }
        return "Until " + shortDate(end - 1, timeZone: timeZone)
    }

    /// "Hit 3 of last 4 weeks", "First week", "One-off goal, 8 weeks left", "Ended Feb 10".
    public static func footnote(
        _ goal: Goal, history: [GoalProgress], now: Int64, timeZone: TimeZone, weekStartsOn: Int
    ) -> String {
        if !goal.repeats, let end = goal.endAt {
            if now >= end { return "Ended " + shortDate(end - 1, timeZone: timeZone) }
            let left = periodsLeft(goal, now: now, timeZone: timeZone, weekStartsOn: weekStartsOn)
            return "One-off goal, \(left) \(goal.period.noun)\(left == 1 ? "" : "s") left"
        }
        guard !history.isEmpty else { return "First \(goal.period.noun)" }
        let hits = history.filter(\.isMet).count
        let last = history.count == 1 ? "last \(goal.period.noun)" : "last \(history.count) \(goal.period.noun)s"
        return "Hit \(hits) of \(last)"
    }

    /// Periods from the current one (included) to the end of a one-off goal; 0 for repeating or ended goals.
    public static func periodsLeft(_ goal: Goal, now: Int64, timeZone: TimeZone, weekStartsOn: Int) -> Int {
        guard let end = goal.endAt, now < end else { return 0 }
        var count = 0
        var cursor = max(now, goal.startAt)
        while cursor < end {
            count += 1
            cursor = GoalService.periodRange(goal.period, containing: cursor, timeZone: timeZone, weekStartsOn: weekStartsOn).end
        }
        return count
    }

    /// The New goal summary: "Study 10 hours every week", "Lecture 4 sessions a day until Feb 10".
    public static func sentence(name: String, _ draft: GoalDraft, timeZone: TimeZone) -> String {
        let amount = amount(draft.metric, draft.target)
        guard !draft.repeats else { return "\(name) \(amount) every \(draft.period.noun)" }
        let until = draft.endAt.map { " until " + shortDate($0 - 1, timeZone: timeZone) } ?? ""
        return "\(name) \(amount) a \(draft.period.noun)\(until)"
    }

    /// Stop screen: "+42m, now 7h 2m of 10h", "+1 session, now 3 of 4 sessions",
    /// "Under 10 min, so not counted as a session".
    public static func impact(_ impact: GoalImpact) -> String {
        let now = progress(impact.progress)
        switch impact.goal.metric {
        case .minutes:
            return "+\(TimeFormat.short(impact.added)), now \(now)"
        case .sessions:
            guard impact.added > 0 else {
                return "Under \(impact.goal.minSessionSeconds / 60) min, so not counted as a session"
            }
            return "+1 session, now \(now)"
        }
    }

    /// "Weeks run Monday to Sunday." under the period picker.
    public static func weekNote(weekStartsOn: Int) -> String {
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let first = (1...7).contains(weekStartsOn) ? weekStartsOn - 1 : 1
        return "Weeks run \(names[first]) to \(names[(first + 6) % 7])."
    }

    /// "Feb 10" in the profile's time zone.
    public static func shortDate(_ instant: Int64, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(instant)))
    }

    /// Minutes written as hours: "10", "1.5", "0.5".
    public static func hours(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60)" : String(format: "%.1f", Double(minutes) / 60)
            .replacingOccurrences(of: ".0", with: "")
    }
}
