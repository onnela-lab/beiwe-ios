import BeiweCore
import XCTest

class PushPayloadSurveyIdsTests: XCTestCase {
    // the server sends survey ids as a JSON list in a string; order decides notification order
    func testListOfIdsKeepsOrder() {
        AssertEqual(try? AppDelegateLogic.surveyIdsFromPushJson("[\"b\",\"a\"]"), ["b", "a"])
    }

    // an empty list is the "just check the server for new surveys" push, it must decode, not throw
    func testEmptyListIsEmpty() {
        AssertEqual(try? AppDelegateLogic.surveyIdsFromPushJson("[]"), [])
    }

    // the app force-unwraps this call on purpose; a non-list must throw so that crash stays the loud failure
    func testNonListThrows() {
        AssertThrowsError(try AppDelegateLogic.surveyIdsFromPushJson("{\"a\":1}"))
        AssertThrowsError(try AppDelegateLogic.surveyIdsFromPushJson("not json"))
    }
}
