import BeiweCore
import XCTest

// BD17: one "upload error" row per upload pass (failed-file count + first error), not one per file
class UploadErrorRowTests: XCTestCase {
    private func failure(_ n: Int, tally: UploadErrorTally) {
        tally.recordFailure(message: "upload ERROR: -1003 for file f\(n)", filename: "f\(n)")
    }

    func testErrorRowForZeroFailuresIsNil() {
        XCTAssertNil(UploadLogLogic.errorRow(failedCount: 0, firstError: "x", firstFile: "f"))
    }

    func testErrorRowSaysCountAndFirstError() {
        let row = UploadLogLogic.errorRow(failedCount: 5, firstError: "boom", firstFile: "a.csv")
        AssertEqual(row?.event, "upload error")
        AssertEqual(row?.msg, "upload errors: 5 files failed; first: boom")
        AssertEqual(row?.d1, "a.csv")
    }

    func testOneFailureSaysOneFile() {
        let row = UploadLogLogic.errorRow(failedCount: 1, firstError: "boom", firstFile: "a.csv")
        AssertEqual(row?.msg, "upload errors: 1 file failed; first: boom")
    }

    // the pass loop is done and every file has completed: N failures -> exactly one row with count N
    func testNFailuresGiveOneRowWithCountN() {
        let tally = UploadErrorTally()
        tally.beginPass()
        for n in 1...7 { failure(n, tally: tally) }
        let row = tally.endPass(inFlight: 0)
        AssertEqual(row?.msg, "upload errors: 7 files failed; first: upload ERROR: -1003 for file f1")
        XCTAssertNil(tally.completed(inFlight: 0))
    }

    func testNoFailuresNoRow() {
        let tally = UploadErrorTally()
        tally.beginPass()
        XCTAssertNil(tally.endPass(inFlight: 0))
    }

    // completions arrive after the dispatch loop returned: the last one flushes
    func testLastCompletionFlushesAfterLoopEnded() {
        let tally = UploadErrorTally()
        tally.beginPass()
        failure(1, tally: tally)
        failure(2, tally: tally)
        XCTAssertNil(tally.endPass(inFlight: 2)) // loop done, 2 files still in flight
        failure(3, tally: tally)
        XCTAssertNil(tally.completed(inFlight: 1))
        let row = tally.completed(inFlight: 0)
        AssertEqual(row?.msg, "upload errors: 3 files failed; first: upload ERROR: -1003 for file f1")
        XCTAssertNil(tally.completed(inFlight: 0))
    }

    // a fast failure while the loop still dispatches must not flush early
    func testCompletionDuringLoopDoesNotFlush() {
        let tally = UploadErrorTally()
        tally.beginPass()
        failure(1, tally: tally)
        XCTAssertNil(tally.completed(inFlight: 0))
        failure(2, tally: tally)
        XCTAssertNil(tally.completed(inFlight: 0))
        AssertEqual(tally.endPass(inFlight: 0)?.msg, "upload errors: 2 files failed; first: upload ERROR: -1003 for file f1")
    }

    // distinct error kinds: still one row, count of all + the first error
    func testDistinctKindsGiveOneRowWithFirstError() {
        let tally = UploadErrorTally()
        tally.beginPass()
        tally.recordFailure(message: "kind A", filename: "a")
        tally.recordFailure(message: "kind B", filename: "b")
        tally.recordFailure(message: "kind C", filename: "c")
        let row = tally.endPass(inFlight: 0)
        AssertEqual(row?.msg, "upload errors: 3 files failed; first: kind A")
        AssertEqual(row?.d1, "a")
    }

    // reset after a flush: the next pass starts at zero and keeps its own first error
    func testTallyResetsAfterFlush() {
        let tally = UploadErrorTally()
        tally.beginPass()
        tally.recordFailure(message: "old", filename: "o")
        XCTAssertNotNil(tally.endPass(inFlight: 0))
        tally.beginPass()
        tally.recordFailure(message: "new", filename: "n")
        AssertEqual(tally.endPass(inFlight: 0)?.msg, "upload errors: 1 file failed; first: new")
    }

    // a lost completion keeps inFlight > 0 at loop end; the next pass's end flushes it (slot aged out)
    func testLostCompletionIsFlushedByNextPass() {
        let tally = UploadErrorTally()
        tally.beginPass()
        failure(1, tally: tally)
        XCTAssertNil(tally.endPass(inFlight: 1))
        tally.beginPass()
        failure(2, tally: tally)
        AssertEqual(tally.endPass(inFlight: 0)?.msg, "upload errors: 2 files failed; first: upload ERROR: -1003 for file f1")
    }

    // many threads recording: the count is exact
    func testConcurrentRecordsAreCounted() {
        let tally = UploadErrorTally()
        tally.beginPass()
        DispatchQueue.concurrentPerform(iterations: 200) { n in failure(n, tally: tally) }
        let row = tally.endPass(inFlight: 0)
        XCTAssertTrue(row?.msg.hasPrefix("upload errors: 200 files failed; first: ") ?? false)
    }
}
