import BeiweCore
import XCTest

class ReachabilityRecordTests: XCTestCase {
    // the first path update writes the starting state so the stream does not begin empty
    func testFirstRunRecordsTheCurrentState() {
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: true, isCellular: false, priorIsCellular: false), "wifi")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: true, isCellular: true, priorIsCellular: true), "cellular")
    }

    // path updates fire often (interface flaps); an unchanged cellular flag must not add rows
    func testUnchangedStateRecordsNothing() {
        AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: false, isCellular: false, priorIsCellular: false))
        AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: false, isCellular: true, priorIsCellular: true))
    }

    // a change in the cellular flag in either direction is the only thing that writes a row
    func testChangedStateRecordsTheNewState() {
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: false, isCellular: true, priorIsCellular: false), "cellular")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(isFirstRun: false, isCellular: false, priorIsCellular: true), "wifi")
    }
}
