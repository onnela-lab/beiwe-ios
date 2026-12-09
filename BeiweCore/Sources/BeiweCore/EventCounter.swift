import Foundation

/// Thread-safe counter: `next()` returns the current value, then increments.
/// App events are logged from timer, upload and main threads at once.
public final class EventCounter {
    private let lock = NSLock()
    private var value: Int

    public init(start: Int = 0) {
        self.value = start
    }

    public var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let v = value
        value += 1
        return v
    }
}
