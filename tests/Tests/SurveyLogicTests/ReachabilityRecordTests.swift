import BeiweCore
import XCTest

class ReachabilityRecordTests: XCTestCase {
    // BD11: an unsatisfied path has isExpensive false and used to read as "wifi"
    func testNetworkStateTruthTable() {
        AssertEqual(ReachabilityManagerLogic.networkState(isSatisfied: true, isExpensive: false), NetworkState.wifi)
        AssertEqual(ReachabilityManagerLogic.networkState(isSatisfied: true, isExpensive: true), NetworkState.cellular)
        AssertEqual(ReachabilityManagerLogic.networkState(isSatisfied: false, isExpensive: false), NetworkState.unreachable)
        AssertEqual(ReachabilityManagerLogic.networkState(isSatisfied: false, isExpensive: true), NetworkState.unreachable)
    }

    // the values are part of the data format (forest docs list these three)
    func testNetworkStateRawValues() {
        AssertEqual(NetworkState.wifi.rawValue, "wifi")
        AssertEqual(NetworkState.cellular.rawValue, "cellular")
        AssertEqual(NetworkState.unreachable.rawValue, "unreachable")
    }

    // no path update seen yet: a guess must never become a row (else the attach at start-up writes a bogus one)
    func testNothingIsRecordedBeforeAStateExists() {
        AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(state: nil, lastRecorded: nil))
        AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(state: nil, lastRecorded: .wifi))
    }

    // the first row of a launch is written whatever the state is, so the stream does not begin empty
    func testFirstRowRecordsTheCurrentState() {
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .wifi, lastRecorded: nil), "wifi")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .cellular, lastRecorded: nil), "cellular")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .unreachable, lastRecorded: nil), "unreachable")
    }

    // path updates fire often (interface flaps); an unchanged state must not add rows
    func testUnchangedStateRecordsNothing() {
        for state in [NetworkState.wifi, .cellular, .unreachable] {
            AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(state: state, lastRecorded: state))
        }
    }

    // wifi -> offline -> wifi: both changes give a row (the old logic wrote nothing for the offline part)
    func testGoingOfflineAndBackRecordsBoth() {
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .unreachable, lastRecorded: .wifi), "unreachable")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .wifi, lastRecorded: .unreachable), "wifi")
    }

    func testCellularAndWifiChangesRecordBothWays() {
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .cellular, lastRecorded: .wifi), "cellular")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .wifi, lastRecorded: .cellular), "wifi")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .unreachable, lastRecorded: .cellular), "unreachable")
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: .cellular, lastRecorded: .unreachable), "cellular")
    }

    // fresh registration: the state is known before the manager exists, and the attach records it (it was lost before)
    func testAttachAfterStateKnownRecordsTheState() {
        let known: NetworkState? = ReachabilityManagerLogic.networkState(isSatisfied: true, isExpensive: false)
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: known, lastRecorded: nil), "wifi")
    }

    // pause, network changes while no manager is attached, resume: the changed state is caught up, one row
    func testResumeAfterPauseRecordsTheChangeMadeWhilePaused() {
        let lastRecordedBeforePause = NetworkState.wifi
        let stateNow = ReachabilityManagerLogic.networkState(isSatisfied: false, isExpensive: false)
        AssertEqual(ReachabilityManagerLogic.reachabilityStateToRecord(state: stateNow, lastRecorded: lastRecordedBeforePause), "unreachable")
        // and a resume with no change writes nothing
        AssertNil(ReachabilityManagerLogic.reachabilityStateToRecord(state: .wifi, lastRecorded: lastRecordedBeforePause))
    }

    // the upload trigger fires on a change to an up state only, not at launch (the timer covers that) and not on going offline
    func testNetworkCameUp() {
        AssertFalse(ReachabilityManagerLogic.networkCameUp(from: nil, to: .wifi))
        AssertFalse(ReachabilityManagerLogic.networkCameUp(from: .wifi, to: .wifi))
        AssertFalse(ReachabilityManagerLogic.networkCameUp(from: .wifi, to: .unreachable))
        AssertTrue(ReachabilityManagerLogic.networkCameUp(from: .unreachable, to: .wifi))
        AssertTrue(ReachabilityManagerLogic.networkCameUp(from: .unreachable, to: .cellular))
        AssertTrue(ReachabilityManagerLogic.networkCameUp(from: .wifi, to: .cellular))
        AssertTrue(ReachabilityManagerLogic.networkCameUp(from: .cellular, to: .wifi))
    }
}
