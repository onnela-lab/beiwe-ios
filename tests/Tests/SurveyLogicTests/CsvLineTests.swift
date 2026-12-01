import BeiweCore
import XCTest

class CsvLineTests: XCTestCase {
    // plain rows are the common case and must not change shape
    func testPlainFieldsAreJoinedWithTheDelimiter() {
        AssertEqual(DataStorageManagerLogic.csvLine(fields: ["1700000000000", "wifi"], sanitize: false, delimiter: ","), "1700000000000,wifi")
    }

    // BD10 pinned: unsanitized streams (ios_log) pass commas and newlines through, which breaks the backend's row split
    func testUnsanitizedFieldsKeepCommasAndNewlines() {
        AssertEqual(DataStorageManagerLogic.csvLine(fields: ["a,b", "c\nd"], sanitize: false, delimiter: ","), "a,b,c\nd")
    }

    // the backend splits rows on the delimiter with no quoting, so a comma in a survey answer would shift the columns
    func testSanitizedCommasBecomeSemicolons() {
        AssertEqual(DataStorageManagerLogic.csvLine(fields: ["a,b", "c"], sanitize: true, delimiter: ","), "a;b,c")
    }

    // the backend joins decrypted lines with a newline, so a newline in an answer would start a junk row
    func testSanitizedTabsAndLineBreaksBecomeSpaces() {
        AssertEqual(DataStorageManagerLogic.csvLine(fields: ["a\tb", "c\r\nd"], sanitize: true, delimiter: ","), "a b,c  d")
    }

    // a stream with no fields still writes an empty line rather than crashing
    func testNoFieldsGiveAnEmptyLine() {
        AssertEqual(DataStorageManagerLogic.csvLine(fields: [], sanitize: true, delimiter: ","), "")
    }
}
