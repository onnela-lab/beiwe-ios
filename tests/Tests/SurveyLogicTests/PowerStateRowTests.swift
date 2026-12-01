import BeiweCore
import XCTest

// backend beiwe-backend constants/data_processing_constants.py REFERENCE_UPLOAD_HEADERS[POWER_STATE][IOS_API]
private let backendHeader = "timestamp,event,level"

class PowerStateRowTests: XCTestCase {
    // the backend matches the header text exactly; this is its constant
    func testHeaderMatchesTheBackendConstant() {
        AssertEqual(powerStateCsvHeaders.joined(separator: ","), backendHeader)
    }

    // a row with a different column count than the header shifts every later column in the backend's parse
    func testRowHasOneValuePerHeaderColumn() {
        AssertEqual(powerStateRow(timestampMs: 1, event: "Full", batteryLevel: 1).count, powerStateCsvHeaders.count)
    }

    // each value lands under its own header name; level is Float text, not a percentage
    func testEachValueIsUnderItsHeaderName() {
        AssertEqual(powerStateRow(timestampMs: 1700000000123, event: "Charging", batteryLevel: 0.5),
                    ["1700000000123", "Charging", "0.5"])
    }

    // iOS reports -1.0 when the level is unknown; the row keeps that text so the backend sees what the device said
    func testUnknownBatteryLevelIsWrittenAsMinusOne() {
        AssertEqual(powerStateRow(timestampMs: 1, event: "PowerUnknown", batteryLevel: -1)[2], "-1.0")
    }

    // the backend reads these two words in the event column for lock changes
    func testLockStateWords() {
        AssertEqual(lockStateEvent(isLocked: true), "Locked")
        AssertEqual(lockStateEvent(isLocked: false), "Unlocked")
    }
}
