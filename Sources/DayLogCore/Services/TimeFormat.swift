import Foundation

/// How durations are written in the app.
public enum TimeFormat {
    /// Live timer: "0:00:09", "0:12:05", "1:02:03", "27:00:00". Negative values show as zero.
    public static func clock(_ seconds: Int64) -> String {
        let s = max(seconds, 0)
        let minutes = (s / 60) % 60
        let secs = s % 60
        return "\(s / 3600):" + pad(minutes) + ":" + pad(secs)
    }

    /// Totals and lists: "0m", "12m", "1h", "1h 25m". Seconds are dropped (rounded down).
    public static func short(_ seconds: Int64) -> String {
        let totalMinutes = max(seconds, 0) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        switch (hours, minutes) {
        case (0, _): return "\(minutes)m"
        case (_, 0): return "\(hours)h"
        default: return "\(hours)h \(minutes)m"
        }
    }

    private static func pad(_ value: Int64) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
