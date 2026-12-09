import Foundation

public enum SensorQueueLogic {
    /// One callback at a time, so rows from a sensor stay in timestamp order.
    public static func makeSerialQueue(name: String) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.maxConcurrentOperationCount = 1
        return queue
    }
}
