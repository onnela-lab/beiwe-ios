import Foundation

/// Owns which upload files are in flight, bounded to `limit`. All access is under one lock.
/// `begin` must run before the request starts, `end` from every completion path (it is idempotent),
/// so an early failure can never leave a name behind.
public final class UploadSlots {
    private let limit: Int
    private let maxAge: TimeInterval
    private let clock: () -> TimeInterval
    private let lock = NSLock()
    private var started: [String: TimeInterval] = [:]

    /// `maxAge`: an entry older than this is dropped at the next `begin`, so a lost completion
    /// cannot hold a slot until relaunch.
    public init(
        limit: Int, maxAge: TimeInterval,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.limit = limit
        self.maxAge = maxAge
        self.clock = clock
    }

    /// false when the name is already in flight or every slot is taken.
    public func begin(_ name: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        started = started.filter { now - $0.value <= maxAge }
        if started[name] != nil || started.count >= limit { return false }
        started[name] = now
        return true
    }

    public func end(_ name: String) {
        lock.lock()
        started[name] = nil
        lock.unlock()
    }

    public func contains(_ name: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return started[name] != nil
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return started.count
    }
}
