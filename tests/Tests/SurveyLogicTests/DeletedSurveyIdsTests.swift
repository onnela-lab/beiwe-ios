import BeiweCore
import XCTest

class DeletedSurveyIdsTests: XCTestCase {
    // nothing active, nothing to remove
    func testNoActiveSurveysGiveNothing() {
        AssertEqual(deletedActiveSurveyIds(activeSurveyIds: [], existingSurveyIds: ["a"]), [])
    }

    // active surveys that still exist stay
    func testExistingSurveysAreNotRemoved() {
        AssertEqual(deletedActiveSurveyIds(activeSurveyIds: ["a", "b"], existingSurveyIds: ["b", "a", "c"]), [])
    }

    // an active survey missing from the database is removed, the others are not
    func testMissingSurveysAreRemovedInActiveOrder() {
        AssertEqual(deletedActiveSurveyIds(activeSurveyIds: ["z", "a", "y"], existingSurveyIds: ["a"]), ["z", "y"])
    }

    // an empty database (e.g. surveys not downloaded yet) removes every active survey
    func testEmptyDatabaseRemovesEverything() {
        AssertEqual(deletedActiveSurveyIds(activeSurveyIds: ["a", "b"], existingSurveyIds: []), ["a", "b"])
    }
}
