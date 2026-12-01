import BeiweCore
import XCTest

class CompletedTriggerSurveyTests: XCTestCase {
    // the one case that must be left alone: done, trigger-only
    func testCompleteTriggerOnlySurveyIsSkipped() {
        AssertTrue(StudyManagerLogic.isCompletedTriggerSurvey(isComplete: true, alwaysAvailable: false, triggerOnFirstDownload: true))
    }

    // an unfinished trigger survey is still live, so its changes apply
    func testIncompleteTriggerSurveyIsNotSkipped() {
        AssertFalse(StudyManagerLogic.isCompletedTriggerSurvey(isComplete: false, alwaysAvailable: false, triggerOnFirstDownload: true))
    }

    // trigger plus always-available is treated as a normal survey
    func testTriggerAndAlwaysAvailableIsNotSkipped() {
        AssertFalse(StudyManagerLogic.isCompletedTriggerSurvey(isComplete: true, alwaysAvailable: true, triggerOnFirstDownload: true))
    }

    // surveys that are not trigger surveys are never skipped, finished or not
    func testNonTriggerSurveysAreNotSkipped() {
        AssertFalse(StudyManagerLogic.isCompletedTriggerSurvey(isComplete: true, alwaysAvailable: false, triggerOnFirstDownload: false))
        AssertFalse(StudyManagerLogic.isCompletedTriggerSurvey(isComplete: false, alwaysAvailable: true, triggerOnFirstDownload: false))
    }
}
