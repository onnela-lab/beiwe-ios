import BeiweCore
import XCTest

class RandomCountNormalizeTests: XCTestCase {
    // BS16: a negative count crashed the survey screen (range with a negative upper bound), so it must read as unset
    func testNegativeCountsBecomeUnset() {
        AssertNil(SurveyLogic.normalizedRandomCount(-5))
        AssertNil(SurveyLogic.normalizedRandomCount(-1))
        AssertNil(SurveyLogic.normalizedRandomCount(Int.min))
    }

    // zero already means "show all" (BS18); unset keeps that single meaning for every non-positive value
    func testZeroBecomesUnset() {
        AssertNil(SurveyLogic.normalizedRandomCount(0))
    }

    // a missing value has to stay missing, not turn into a number
    func testMissingCountStaysUnset() {
        AssertNil(SurveyLogic.normalizedRandomCount(nil))
    }

    // the fix must not touch real limits
    func testPositiveCountsAreKept() {
        AssertEqual(SurveyLogic.normalizedRandomCount(1), 1)
        AssertEqual(SurveyLogic.normalizedRandomCount(3), 3)
    }
}
