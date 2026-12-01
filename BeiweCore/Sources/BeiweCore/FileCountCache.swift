import Foundation

/// false if never computed, expired, or the clock went backwards
public func fileCountCacheIsFresh(computedAt: TimeInterval?, now: TimeInterval, interval: TimeInterval) -> Bool {
    guard let computedAt = computedAt else { return false }
    let age = now - computedAt
    return age >= 0 && age < interval
}
