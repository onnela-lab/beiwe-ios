import BeiweCore
import Foundation
import XCTest

class EventCounterTests: XCTestCase {
    func testNextCountsFromZeroInOrder() {
        let counter = EventCounter()
        XCTAssertEqual(counter.next(), 0)
        XCTAssertEqual(counter.next(), 1)
        XCTAssertEqual(counter.next(), 2)
        XCTAssertEqual(counter.current, 3)
    }

    // mBD20: eventCount was read-modify-write from several threads without a lock
    func testNextFromManyThreadsGivesUniqueValuesAndRightTotal_mBD20() {
        let counter = EventCounter()
        let threads = 8
        let perThread = 10000
        var perThreadValues = [[Int]](repeating: [], count: threads)
        let mergeLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: threads) { t in
            var mine = [Int]()
            mine.reserveCapacity(perThread)
            for _ in 0..<perThread { mine.append(counter.next()) }
            mergeLock.lock()
            perThreadValues[t] = mine
            mergeLock.unlock()
        }
        let all = perThreadValues.flatMap { $0 }
        XCTAssertEqual(all.count, threads * perThread)
        XCTAssertEqual(Set(all).count, threads * perThread)
        XCTAssertEqual(all.min(), 0)
        XCTAssertEqual(all.max(), threads * perThread - 1)
        XCTAssertEqual(counter.current, threads * perThread)
    }
}
