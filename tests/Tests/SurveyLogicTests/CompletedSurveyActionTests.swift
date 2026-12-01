import BeiweCore
import XCTest

private func action(_ complete: Bool, always: Bool, trigger: Bool) -> CompletedSurveyAction {
    return StudyManagerLogic.completedSurveyAction(isComplete: complete, alwaysAvailable: always, triggerOnFirstDownload: trigger)
}

class CompletedSurveyActionTests: XCTestCase {
    // an unfinished survey must never be touched, whatever kind it is
    func testIncompleteSurveysAreKept() {
        for always in [false, true] {
            for trigger in [false, true] {
                AssertEqual(action(false, always: always, trigger: trigger), .keepAsIs)
            }
        }
    }

    // a finished always-available survey is reset so the participant can take it again
    func testCompleteAlwaysAvailableIsReset() {
        AssertEqual(action(true, always: true, trigger: false), .resetForRetake)
    }

    // a finished ordinary survey leaves the active list for good
    func testCompleteOrdinarySurveyIsRemoved() {
        AssertEqual(action(true, always: false, trigger: false), .removeFromActiveSurveys)
    }

    // a finished trigger survey stays (complete) in the list: that is how it is kept from re-triggering
    func testCompleteTriggerSurveyIsKept() {
        AssertEqual(action(true, always: false, trigger: true), .keepAsIs)
    }

    // both flags set: the always-available rule wins and the survey is reset
    func testAlwaysAvailableWinsOverTrigger() {
        AssertEqual(action(true, always: true, trigger: true), .resetForRetake)
    }
}
