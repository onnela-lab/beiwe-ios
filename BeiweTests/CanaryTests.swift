import XCTest

/// Proves the TSan gate bites: a deliberate unlocked counter race must show up as a report in the test's window.
/// Only runs with `XT_CANARY=1 xt` (skipped otherwise, so the default run stays free of known races).
final class CanaryTests: XCTestCase {
    func testDeliberateRaceIsReported() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XT_CANARY"] == "1", "canary only with XT_CANARY=1")
        let tsan = TSanWindow()
        XCTAssertTrue(tsan.configured, "TSAN_OPTIONS has no log_path: run through `xt`")
        let counter = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        counter.initialize(to: 0)
        defer { counter.deallocate() }
        let group = DispatchGroup()
        for _ in 0..<2 {
            group.enter()
            DispatchQueue.global().async {
                for _ in 0..<20_000 { counter.pointee += 1 }  // the race: no lock, no atomic
                group.leave()
            }
        }
        group.wait()
        let text = tsan.newText()
        let count = TSanWindow.reportCount(in: text)
        print("CANARY reports in window: \(count); bites: \(count > 0 ? "yes" : "no")")
        XCTAssertGreaterThan(count, 0, "canary: deliberate race produced no TSan report; the gate does not bite")
        _ = tsan.save(text: text, test: "CanaryTests.testDeliberateRaceIsReported")
    }
}
