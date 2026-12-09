import BeiweCore
import XCTest

class SensorQueueLogicTests: XCTestCase {
    // default OperationQueue() runs callbacks concurrently; sensor rows must stay in order
    func testMakeSerialQueueIsSerialAndNamed_mBD39() {
        let queue = SensorQueueLogic.makeSerialQueue(name: "beiwe.test")
        XCTAssertEqual(queue.maxConcurrentOperationCount, 1)
        XCTAssertEqual(queue.name, "beiwe.test")
    }
}
