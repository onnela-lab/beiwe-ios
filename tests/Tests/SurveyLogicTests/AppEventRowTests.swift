import BeiweCore
import XCTest

private func row(event: String = "e", msg: String = "m", d1: String = "1", d2: String = "2", d3: String = "3", eventCount: Int = 7) -> [String] {
    return AppEventManagerLogic.appEventRow(timestampMs: 1700000000123, launchId: "L", memoryUsage: "55", batteryLevel: "0.5",
                       event: event, msg: msg, d1: d1, d2: d2, d3: d3, eventCount: eventCount)
}

class AppEventRowTests: XCTestCase {
    // the backend reads ios_log columns by position, so the order is the contract
    func testColumnsFollowTheHeaderOrder() {
        AssertEqual(row(), ["1700000000123", "L", "55", "0.5", "e", "m", "1", "2", "3", "7"])
    }

    // d4 is the running event counter, written as a plain integer
    func testEventCounterIsTheLastColumn() {
        AssertEqual(row(eventCount: 0).last, "0")
        AssertEqual(row(eventCount: 12345).last, "12345")
    }

    // logAppEvent defaults msg and d1..d3 to empty strings; they must stay as empty columns, not be dropped
    func testEmptyDetailFieldsKeepTheirColumns() {
        AssertEqual(row(msg: "", d1: "", d2: "", d3: "").count, 10)
        AssertEqual(row(msg: "", d1: "", d2: "", d3: ""), ["1700000000123", "L", "55", "0.5", "e", "", "", "", "", "7"])
    }
}
