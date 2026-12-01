import Foundation

/// When the data files rotate. Returns the next rotation time if one is due now, nil if not.
/// Due is strictly after the scheduled time, so a tick exactly on it waits one more tick.
/// The next time counts from `now`, not from the old schedule, so late ticks shift the schedule (same drift as the service toggle, BD12).
public func nextNewFilesTimeIfDue(now: Date, scheduledAt: Date, intervalSeconds: Int) -> Date? {
    guard now > scheduledAt else {
        return nil
    }
    return Date(timeIntervalSince1970: now.timeIntervalSince1970 + Double(intervalSeconds))
}
