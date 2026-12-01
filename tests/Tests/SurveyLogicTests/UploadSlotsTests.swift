import XCTest
@testable import SurveyQuestionDisplayLogic

/// source: Beiwe/Util/UploadSlots.swift, copied by run_tests.sh. BD8: in-flight upload bookkeeping.
class UploadSlotsTests: XCTestCase {
    /// settable clock so age rules need no sleeping
    final class Clock {
        var now: TimeInterval = 1000
    }

    func testBoundedAtThree() {
        let slots = UploadSlots(limit: 3, maxAge: 180)
        XCTAssertTrue(slots.begin("a"))
        XCTAssertTrue(slots.begin("b"))
        XCTAssertTrue(slots.begin("c"))
        XCTAssertFalse(slots.begin("d"))
        XCTAssertEqual(slots.count, 3)
        slots.end("b")
        XCTAssertTrue(slots.begin("d"))
        XCTAssertEqual(slots.count, 3)
    }

    func testDuplicateBeginRefused() {
        let slots = UploadSlots(limit: 3, maxAge: 180)
        XCTAssertTrue(slots.begin("a"))
        XCTAssertFalse(slots.begin("a"))
        XCTAssertEqual(slots.count, 1)
        XCTAssertTrue(slots.contains("a"))
        XCTAssertFalse(slots.contains("b"))
    }

    func testEndBeforeBeginLeavesNothingStuck() {
        let slots = UploadSlots(limit: 3, maxAge: 180)
        slots.end("a")  // the old bug: failure ran before the add
        XCTAssertEqual(slots.count, 0)
        XCTAssertTrue(slots.begin("a"))
        slots.end("a")
        XCTAssertEqual(slots.count, 0)
    }

    func testEndTwiceHarmless() {
        let slots = UploadSlots(limit: 3, maxAge: 180)
        XCTAssertTrue(slots.begin("a"))
        XCTAssertTrue(slots.begin("b"))
        slots.end("a")
        slots.end("a")
        XCTAssertEqual(slots.count, 1)
        XCTAssertTrue(slots.contains("b"))
    }

    func testStuckEntryDroppedAfterMaxAge() {
        let clock = Clock()
        let slots = UploadSlots(limit: 3, maxAge: 180, clock: { clock.now })
        XCTAssertTrue(slots.begin("a"))
        XCTAssertTrue(slots.begin("b"))
        XCTAssertTrue(slots.begin("c"))
        XCTAssertFalse(slots.begin("d"))
        clock.now += 180  // exactly maxAge: still held
        XCTAssertFalse(slots.begin("d"))
        clock.now += 1
        XCTAssertTrue(slots.begin("d"))  // all three stale ones dropped
        XCTAssertEqual(slots.count, 1)
        XCTAssertTrue(slots.begin("a"))  // a stale name can go again
    }

    func testStaleDropOnlyTouchesOldEntries() {
        let clock = Clock()
        let slots = UploadSlots(limit: 3, maxAge: 180, clock: { clock.now })
        XCTAssertTrue(slots.begin("old"))
        clock.now += 100
        XCTAssertTrue(slots.begin("new"))
        clock.now += 100  // old is 200 s, new is 100 s
        XCTAssertTrue(slots.begin("third"))
        XCTAssertFalse(slots.contains("old"))
        XCTAssertTrue(slots.contains("new"))
        XCTAssertEqual(slots.count, 2)
    }

    func testBackwardsClockKeepsEntries() {
        let clock = Clock()
        let slots = UploadSlots(limit: 1, maxAge: 180, clock: { clock.now })
        XCTAssertTrue(slots.begin("a"))
        clock.now -= 500
        XCTAssertFalse(slots.begin("b"))
    }

    func testStressNeverExceedsLimitAndDrainsToZero() {
        let limit = 3
        let slots = UploadSlots(limit: limit, maxAge: 180)
        let inside = NSLock()
        var current = 0
        var peak = 0
        var granted = 0
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for i in 0..<2000 {
                let name = "f\((worker * 7 + i) % 12)"
                if slots.begin(name) {
                    inside.lock()
                    current += 1; granted += 1; peak = max(peak, current)
                    inside.unlock()
                    _ = slots.count
                    inside.lock(); current -= 1; inside.unlock()
                    slots.end(name)  // exactly once per begin, as the app does
                } else {
                    slots.end("never-begun")
                }
            }
        }
        XCTAssertLessThanOrEqual(peak, limit)
        XCTAssertGreaterThan(granted, 0)
        XCTAssertEqual(slots.count, 0)
    }
}
