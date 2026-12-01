import BeiweCore
import XCTest

class SurveyBadgeCountTests: XCTestCase {
    // no surveys must clear the badge rather than leave an old number
    func testNoSurveysGiveZero() {
        AssertEqual(StudyManagerLogic.unfinishedSurveyBadgeCount([]), 0)
    }

    // only surveys the participant still has to do show on the icon
    func testOnlyIncompleteSurveysCount() {
        AssertEqual(StudyManagerLogic.unfinishedSurveyBadgeCount([(isComplete: false, alwaysAvailable: false),
                                                (isComplete: true, alwaysAvailable: false),
                                                (isComplete: false, alwaysAvailable: false)]), 2)
    }

    // an always-available survey is never complete or due, so counting it would leave the badge stuck on
    func testAlwaysAvailableSurveysAreNotCounted() {
        AssertEqual(StudyManagerLogic.unfinishedSurveyBadgeCount([(isComplete: false, alwaysAvailable: true),
                                                (isComplete: true, alwaysAvailable: true)]), 0)
    }
}
