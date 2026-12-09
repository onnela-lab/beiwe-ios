import BeiweCore
import XCTest

class FakeStudySeedTests: XCTestCase {
    // the tooling's own host: must pass, or no seed run could start
    func testToolingHostIsAccepted() {
        AssertTrue(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://fakestudy.invalid"))
        AssertTrue(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://FakeStudy.INVALID/path"))
    }

    // a real server in the seed file would receive uploaded sensor data
    func testRealHostIsRefused() {
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://studies.example.org"))
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://invalid.example.org"))
    }

    // ".invalid" elsewhere in the string must not count: only the parsed host decides
    func testInvalidOutsideTheHostIsRefused() {
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://real.example.org/x.invalid"))
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://a.invalid@real.example.org"))
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "https://real.example.org?h=a.invalid"))
    }

    // a missing or unparseable URL has no host to trust
    func testMissingOrBadUrlIsRefused() {
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: nil))
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: ""))
        AssertFalse(AppDelegateLogic.isFakeStudyHost(customApiUrl: "not a url"))
    }
}
