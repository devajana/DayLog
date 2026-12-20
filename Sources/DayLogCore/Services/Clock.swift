import Foundation

/// Source of "now" as UTC epoch seconds.
///
/// Named `AppClock` (not `Clock`) because Swift's standard library already has a `Clock` protocol.
/// Every service that needs the current time takes an `AppClock`, so tests control time exactly.
public protocol AppClock {
    func now() -> Int64
}

/// The real clock, used in the app.
public struct SystemClock: AppClock {
    public init() {}

    public func now() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }
}

/// A manually controlled clock, used in tests.
public final class FixedClock: AppClock {
    public private(set) var current: Int64

    public init(_ start: Int64) {
        self.current = start
    }

    public func now() -> Int64 { current }

    public func set(_ value: Int64) { current = value }

    public func advance(by seconds: Int64) { current += seconds }
}
