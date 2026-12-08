import BeiweCore
import XCTest

class LastAppStartTests: XCTestCase {
    // 1700000000 = 2023-11-14 22:13:20 UTC; New York is UTC-5 then. Text is what the server stores in last_app_start.
    private let start = Date(timeIntervalSince1970: 1700000000)

    // the server field keeps its old text format: "y-MM-dd HH:mm:ss <zone id>"
    func testTextIsLocalTimeThenZoneId() {
        let text = AppDelegateLogic.startTimeText(start, timeZone: TimeZone(identifier: "America/New_York")!)
        AssertEqual(text, "2023-11-14 17:13:20 America/New_York")
    }

    // the same start time must read differently in two zones, so the zone id is not decoration
    func testTwoZonesGiveTwoTexts() {
        let ny = AppDelegateLogic.startTimeText(start, timeZone: TimeZone(identifier: "America/New_York")!)
        let tokyo = AppDelegateLogic.startTimeText(start, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        AssertEqual(tokyo, "2023-11-15 07:13:20 Asia/Tokyo")
        AssertNotEqual(ny, tokyo)
    }

    // source guard: last_app_start was once rewritten every 60 s by deviceInfoUpdateLoop; it must be set once, at launch
    // (the write is in didFinishLaunching, above the loop function in AppDelegate.swift)
    func testAppSourceSetsLastAppStartOnceBeforeTheLoop() {
        let write = "Ephemerals.lastAppStart = "
        let sources = Fixtures.appSources
        let writes = sources.reduce(0) { $0 + $1.text.components(separatedBy: write).count - 1 }
        AssertEqual(writes, 1)
        let delegate = sources.first { $0.path.hasSuffix("/AppDelegate.swift") }?.text ?? ""
        let writeAt = delegate.range(of: write)?.lowerBound
        let loopAt = delegate.range(of: "func deviceInfoUpdateLoop")?.lowerBound
        AssertNotNil(writeAt)
        AssertNotNil(loopAt)
        AssertTrue(writeAt! < loopAt!, "write must be at launch, not in deviceInfoUpdateLoop")
    }

    // pins the helper to the app's old text: dateFormat() (Common.swift) + " " + zone id (AppDelegate.currentTimestamp)
    func testTextEqualsOldAppFormat() {
        let zone = TimeZone(identifier: "Europe/Berlin")!
        let old = DateFormatter()
        old.timeZone = zone
        old.dateFormat = "y-MM-dd HH:mm:ss" // copy of the format string in dateFormat()
        AssertEqual(AppDelegateLogic.startTimeText(start, timeZone: zone), old.string(from: start) + " " + zone.identifier)
    }
}
