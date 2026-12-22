import BeiweCore
import XCTest

class Bs41CandidateTests: XCTestCase {
    // BS41-C1: pins today's behavior, a failed registration keeps the typed patient id and URL
    func testFailedRegistrationKeepsTypedCredentials() {
        let c = RegistrationLogic.apiCredentials(
            previous: ("", nil), typed: ("abc12345", "https://typo.example"), succeeded: false)
        AssertEqual(c.patientId, "abc12345")
        AssertEqual(c.customApiUrl, "https://typo.example")
    }

    // BS41-C1: desired behavior (credentials roll back on failure); fails today, so expected failure until Eli reviews
    func testFailedRegistrationShouldRollBackCredentials() {
        let c = RegistrationLogic.apiCredentials(
            previous: ("", nil), typed: ("abc12345", "https://typo.example"), succeeded: false)
        XCTExpectFailure("BS41-C1: no rollback today") {
            AssertEqual(c.patientId, "")
            AssertNil(c.customApiUrl)
        }
    }

    // BS41-C4: pins today's behavior, a failed FCM send schedules a 30 minute retry and a good one none
    func testFailedFcmSendSchedulesRetry() {
        AssertEqual(FcmRetryLogic.retryDelay(errorString: "status code 500", period: 1800), 1800)
        AssertNil(FcmRetryLogic.retryDelay(errorString: "", period: 1800))
    }

    // BS41-C4: desired behavior (one chain however many foregrounds); fails today, expected failure until Eli reviews
    func testRepeatedFailedFcmSendsShouldKeepOneChain() {
        XCTExpectFailure("BS41-C4: every failed send starts its own chain") {
            AssertEqual(FcmRetryLogic.liveChains(afterFailedSends: 5), 1)
        }
    }

    // BS41-C13: pins today's behavior, each startStudyDataServices call adds one more observer
    func testEachStartAddsAnObserver() {
        AssertEqual(NetworkObserverLogic.observers(afterStartCalls: 3), 3)
    }

    // BS41-C13: desired behavior (one observer however many logins); fails today, expected failure until Eli reviews
    func testRepeatedStartsShouldKeepOneObserver() {
        XCTExpectFailure("BS41-C13: observer added on every call") {
            AssertEqual(NetworkObserverLogic.observers(afterStartCalls: 3), 1)
        }
    }
}
