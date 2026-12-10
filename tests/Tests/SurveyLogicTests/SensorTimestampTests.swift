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

// BD7: a sample is converted to wall-clock time when it arrives; the offset of its own session is used, and the row
// writer adds nothing. These pin the rule the 4 motion managers share.
class SampleWallTimeTests: XCTestCase {
    private let offsetA = 1_700_000_000.25

    // same session: uptime plus that session's offset
    func testSameSessionAddsOffset() {
        AssertEqual(SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offsetA), 1_700_000_100.25)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offsetA)),
                    1_700_000_100_250)
    }

    // the sample is converted at arrival with offset A; a later session (offset B) must not move the row time
    func testLaterOffsetChangeDoesNotMoveAConvertedSample() {
        var offset = offsetA
        var cache = [SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offset)]
        offset = offsetA + 7   // next startCollecting reset
        cache.append(SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offset))
        // flush after the reset: row times come from the cached values only
        AssertEqual(cache.map { SensorDataLogic.wallTimeMs(wallTimeSeconds: $0) }, [1_700_000_100_250, 1_700_000_107_250])
    }

    // device slept 1 h in the off-period: offset B = A + 3600. A sample of session 1 keeps its A-based time, a sample
    // of session 2 with the same uptime reading lands an hour later.
    func testSleepJumpDoesNotShiftBufferedSample() {
        let offsetB = offsetA + 3600
        let oldSample = SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offsetA)
        let newSample = SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 100, offset: offsetB)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: oldSample), 1_700_000_100_250)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: newSample), 1_700_003_700_250)
    }

    func testZeroUptimeAndZeroOffset() {
        AssertEqual(SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 0, offset: 0), 0)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: 0), 0)
        AssertEqual(SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 0, offset: offsetA), offsetA)
    }

    // ~30 days of uptime plus a 2030 epoch offset stays exact in Int64 milliseconds
    func testLargeValues() {
        let wall = SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 2_592_000.5, offset: 1_900_000_000)
        AssertEqual(wall, 1_902_592_000.5)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: wall), 1_902_592_000_500)
    }

    // the row ms cuts sub-millisecond digits and equals sensorTimestampMs for the same inputs
    func testRowMsTruncatesLikeSensorTimestampMs() {
        let wall = SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 0.0019, offset: 1_700_000_000)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: wall), 1_700_000_000_001)
        let wall2 = SensorDataLogic.sampleWallTimeSeconds(sampleUptime: 0.0009, offset: 1_700_000_000)
        AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: wall2), 1_700_000_000_000)
        for uptime in [0.0, 0.0009, 0.0019, 123.4567, 98765.4321] {
            AssertEqual(SensorDataLogic.wallTimeMs(wallTimeSeconds: SensorDataLogic.sampleWallTimeSeconds(sampleUptime: uptime, offset: offsetA)),
                        SensorDataLogic.sensorTimestampMs(uptimeSeconds: uptime, offsetSince1970: offsetA))
        }
    }
}
