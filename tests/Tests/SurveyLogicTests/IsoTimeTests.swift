import XCTest
import BeiweCore
@testable import SurveyQuestionDisplayLogic

/// source: BeiweCore/Sources/BeiweCore/IsoStringToTimeInterval.swift (the app calls the same code)
/// The default time zone is set to New York to mimic a New York phone.
class IsoTimeTests: XCTestCase {
    var savedZone: TimeZone!

    override func setUp() {
        savedZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
    }

    override func tearDown() {
        NSTimeZone.default = savedZone
    }

    func testDstGapIsReadAsUTC() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-03-08T02:30:00"), 1772937000)
    }

    func testZonelessIsUTC() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-01-15T14:00:00"), 1768485600)
    }

    func testOffsetIsHonored() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-01-15T09:00:00-05:00"), 1768485600)
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-01-15T09:00:00-0500"), 1768485600)
    }

    func testZuluIsHonored() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-01-15T14:00:00Z"), 1768485600)
    }

    func testZuluWithFractionalSecondsIsHonored() {
        XCTAssertEqual(
            AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-01-15T14:00:00.123Z"), 1768485600.123, accuracy: 0.0005
        )
    }

    func testFallBackHour() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "2026-11-01T06:30:00"), 1793514600)
    }

    func testNilIsZero() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: nil), 0)
    }

    func testGarbageIsZero() {
        XCTAssertEqual(AppDelegateLogic.isoStringToTimeInterval(timeString: "garbage"), 0)
    }
}
