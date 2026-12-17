import Foundation

// Short name used at call sites.
public typealias TGuard = TimeGuardLogic

/// Guard for stored absolute "next time" values against a phone clock that moved back (CR8, BD26).
/// A normal run stores exactly now + interval, so a stored time further away than that can only come from
/// a clock that was ahead or from a shortened interval. Times are whole seconds since 1970.
public enum TimeGuardLogic {
    /// Strictly greater than one interval ahead: the boundary value is what a normal run stores.
    /// A zero or negative interval counts as zero (bad server value), never as "always due".
    public static func nextTimeIsFarFuture(now: Int64, next: Int64, interval: Int64) -> Bool {
        let (ahead, overflow) = next.subtractingReportingOverflow(now)
        return overflow || ahead > max(interval, 0)
    }

    /// The stored time to act on: a far-future value is cut to now + interval, everything else is unchanged.
    public static func effectiveNextTime(now: Int64, next: Int64, interval: Int64) -> Int64 {
        guard nextTimeIsFarFuture(now: now, next: next, interval: interval) else {
            return next
        }
        return now + max(interval, 0)
    }
}
