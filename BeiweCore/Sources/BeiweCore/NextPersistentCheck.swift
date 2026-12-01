import Foundation

/// Persisted "next check" time: whole epoch seconds, `now` truncated, then the interval added.
/// It counts from now (not from the old value), so a late check pushes every later one back.
public func nextPersistentCheckTime(now: Date, intervalSeconds: Int64) -> Int64 {
    return Int64(now.timeIntervalSince1970) + intervalSeconds
}
