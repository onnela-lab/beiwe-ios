import BeiweCore
import XCTest

class NextPersistentCheckTests: XCTestCase {
    // the stored value is whole epoch seconds plus the interval
    func testAddsIntervalToNowInSeconds() {
        AssertEqual(StudyManagerLogic.nextPersistentCheckTime(now: Date(timeIntervalSince1970: 1_700_000_000), intervalSeconds: 3600), 1_700_003_600)
    }

    // the fraction of a second is dropped before the interval is added, never rounded up
    func testFractionalSecondsAreTruncated() {
        AssertEqual(StudyManagerLogic.nextPersistentCheckTime(now: Date(timeIntervalSince1970: 1_700_000_000.999), intervalSeconds: 10), 1_700_000_010)
    }

    // a zero interval makes the check due again on the next tick (settings value of 0 from the server)
    func testZeroIntervalIsNow() {
        AssertEqual(StudyManagerLogic.nextPersistentCheckTime(now: Date(timeIntervalSince1970: 1_700_000_000), intervalSeconds: 0), 1_700_000_000)
    }
}
