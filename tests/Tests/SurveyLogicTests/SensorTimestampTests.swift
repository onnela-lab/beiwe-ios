import BeiweCore
import XCTest

class SensorTimestampTests: XCTestCase {
    // uptime plus the boot offset is the epoch time, in milliseconds
    func testAddsOffsetAndConvertsToMilliseconds() {
        AssertEqual(SensorDataLogic.sensorTimestampMs(uptimeSeconds: 100, offsetSince1970: 1_700_000_000), 1_700_000_100_000)
    }

    // pinned: sub-millisecond fractions are cut, never rounded up
    func testSubMillisecondFractionIsTruncated() {
        AssertEqual(SensorDataLogic.sensorTimestampMs(uptimeSeconds: 0.0019, offsetSince1970: 1_700_000_000), 1_700_000_000_001)
        AssertEqual(SensorDataLogic.sensorTimestampMs(uptimeSeconds: 0.0009, offsetSince1970: 1_700_000_000), 1_700_000_000_000)
    }

    // a device that has just booted has uptime near zero; the offset alone gives the time
    func testZeroUptimeGivesTheOffset() {
        AssertEqual(SensorDataLogic.sensorTimestampMs(uptimeSeconds: 0, offsetSince1970: 1_700_000_000.5), 1_700_000_000_500)
    }
}
