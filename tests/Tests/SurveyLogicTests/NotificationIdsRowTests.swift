import BeiweCore
import XCTest

// BS28: the survey's push notification ids are written to the timings file as one "notification ids" row
class NotificationIdsRowTests: XCTestCase {
    func testSeveralIdsAreJoinedWithSemicolon() {
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: "a,b,c"), "a;b;c")
    }

    func testOneIdIsKeptAsIs() {
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: "uitest-notification-BS28"), "uitest-notification-BS28")
    }

    // opened without a push, or nothing usable stored: no row
    func testNoIdsGiveNoRow() {
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: nil), nil)
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: ""), nil)
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: ",,"), nil)
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: " , "), nil)
    }

    // the stored string is comma joined; the csv delimiter must not survive in the answer
    func testSeparatorIsNotTheDelimiter() {
        let answer = SurveyLogic.notificationIdsRowAnswer(stored: "a,b") ?? ""
        XCTAssertFalse(answer.contains(","))
        AssertEqual(answer, "a;b")
    }

    func testWhitespaceIsTrimmedAndEmptiesDropped() {
        AssertEqual(SurveyLogic.notificationIdsRowAnswer(stored: " a , ,b ,"), "a;b")
    }

    // full row as the presenter writes it (question nil): 4 empty cells, ids in answer (column 6), event last
    func testFullCsvLineKeepsSevenColumns() {
        let answer = SurveyLogic.notificationIdsRowAnswer(stored: "a,b") ?? ""
        let row = ["1700000000000", "", "", "", "", answer, "notification ids"]
        let line = DataStorageManagerLogic.csvLine(fields: row, sanitize: true, delimiter: ",")
        let cols = line.components(separatedBy: ",")
        AssertEqual(cols.count, 7)
        AssertEqual(cols[5], "a;b")
        AssertEqual(cols[6], "notification ids")
    }
}
