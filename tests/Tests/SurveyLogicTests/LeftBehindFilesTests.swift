import XCTest
import BeiweCore
@testable import SurveyQuestionDisplayLogic

/// source: BeiweCore/Sources/BeiweCore/LeftBehindFiles.swift (the app calls the same code)
class LeftBehindFilesTests: XCTestCase {
    let abs = "/var/mobile/App/Library/Application Support/currentdata/pid_accel_1.csv"

    func testAbsoluteEntryMatchesItsFile() {
        XCTAssertEqual(DataStorageManagerLogic.leftBehindFilesToMove(entries: [abs], directoryListing: ["pid_accel_1.csv"]), ["pid_accel_1.csv"])
    }

    func testRelativeNameMatches() {
        XCTAssertEqual(DataStorageManagerLogic.leftBehindFilesToMove(entries: ["pid_accel_1.csv"], directoryListing: ["pid_accel_1.csv"]), ["pid_accel_1.csv"])
    }

    func testEntryForMissingFileIsDropped() {
        XCTAssertEqual(DataStorageManagerLogic.leftBehindEntriesToKeep(entries: [abs], directoryListing: ["other.csv"]), [])
        XCTAssertEqual(DataStorageManagerLogic.leftBehindFilesToMove(entries: [abs], directoryListing: ["other.csv"]), [])
    }

    func testEntryWhoseFileIsStillPresentIsKept() {
        XCTAssertEqual(DataStorageManagerLogic.leftBehindEntriesToKeep(entries: [abs], directoryListing: ["pid_accel_1.csv"]), [abs])
    }

    func testUnrelatedFilesAreNotTouched() {
        let listing = ["pid_accel_1.csv", "pid_gps_2.csv", "notes.txt"]
        XCTAssertEqual(DataStorageManagerLogic.leftBehindFilesToMove(entries: [abs], directoryListing: listing), ["pid_accel_1.csv"])
        XCTAssertEqual(DataStorageManagerLogic.leftBehindEntriesToKeep(entries: [abs], directoryListing: listing), [abs])
    }

    func testOldComparisonNeverMatched_oldBehavior_BD5() {
        // old code compared absolute entry vs relative name, never matched
        let listing = ["pid_accel_1.csv"]
        XCTAssertFalse([abs].contains(listing[0]))
        XCTAssertFalse(listing.contains(abs))
    }
}
