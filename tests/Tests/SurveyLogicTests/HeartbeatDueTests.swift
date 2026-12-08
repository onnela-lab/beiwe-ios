import BeiweCore
import XCTest

class HeartbeatDueTests: XCTestCase {
    // the first heartbeat after launch compares against lastHeartbeat = 0, a huge gap, and must send
    func testHugeGapIsDue() {
        AssertTrue(HeartbeatLogic.heartbeatDue(secondsSincePrior: 1_700_000_000))
    }

    // the rate limit exists so that the four heartbeat triggers do not all send
    func testUnderTheLimitIsNotDue() {
        AssertFalse(HeartbeatLogic.heartbeatDue(secondsSincePrior: 10))
        AssertFalse(HeartbeatLogic.heartbeatDue(secondsSincePrior: 298.9))
    }

    // pinned: one second of earliness is allowed so a tick at 299.999 s does not double the period
    func testExactlyTheLimitMinusOneSecondIsDue() {
        AssertTrue(HeartbeatLogic.heartbeatDue(secondsSincePrior: 299))
        AssertTrue(HeartbeatLogic.heartbeatDue(secondsSincePrior: 300))
    }

    // BD30: clock moved back, a negative gap must not silence the heartbeat until the clock catches up
    func testNegativeGapIsDue() {
        AssertTrue(HeartbeatLogic.heartbeatDue(secondsSincePrior: -1))
        AssertTrue(HeartbeatLogic.heartbeatDue(secondsSincePrior: -86_400))
    }

    // BD30 boundary: zero gap is two triggers in the same instant, still rate limited
    func testZeroGapIsNotDue() {
        AssertFalse(HeartbeatLogic.heartbeatDue(secondsSincePrior: 0))
    }
}
