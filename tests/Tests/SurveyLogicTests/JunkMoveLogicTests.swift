import BeiweCore
import XCTest

/// BU1 / BU2 (human_text/p5-upload-folder-audit.md): which files `moveUnknownJunkToUpload` may move, how the
/// left-behind list splits, which temp recordings the launch cleanup spares.
class JunkMoveLogicTests: XCTestCase {
    let suffix = ".csv"

    // MARK: junkMoveCandidates

    func testOnlyUploadNamesWithoutALiveOwnerAreCandidates() {
        let listing = ["a_accel_1.csv", "a_ios_log_2.csv", "a_voiceRecording_s_3.mp4", "notes.txt", "a_gyro_4.wav"]
        let got = DataStorageManagerLogic.junkMoveCandidates(
            listing: listing, openFileNames: ["a_ios_log_2.csv"], dataFileSuffix: suffix)
        XCTAssertEqual(got, ["a_accel_1.csv", "a_voiceRecording_s_3.mp4", "a_gyro_4.wav"])
    }

    func testNoLiveOwnersMeansEveryUploadNameMoves() {
        let listing = ["a_accel_1.csv", "x.mp4", "n.txt"]
        XCTAssertEqual(
            DataStorageManagerLogic.junkMoveCandidates(listing: listing, openFileNames: [], dataFileSuffix: suffix),
            ["a_accel_1.csv", "x.mp4"])
    }

    func testLiveOwnerMatchesOnTheLastPathComponent() {
        let listing = ["sub/a_accel_1.csv", "a_accel_2.csv"]
        let got = DataStorageManagerLogic.junkMoveCandidates(
            listing: listing, openFileNames: ["a_accel_1.csv"], dataFileSuffix: suffix)
        XCTAssertEqual(got, ["a_accel_2.csv"])
    }

    func testEmptyListingGivesNothing() {
        XCTAssertEqual(DataStorageManagerLogic.junkMoveCandidates(listing: [], openFileNames: ["a.csv"], dataFileSuffix: suffix), [])
    }

    // MARK: splitLeftBehind

    func testSplitSeparatesCurrentDataEntriesFromOthers() {
        let current = "/app/Library/Application Support/currentdata"
        let inCurrent = current + "/a_accel_1.csv"
        let temp = "/tmp/a_voiceRecording_s_2.mp4"
        let split = DataStorageManagerLogic.splitLeftBehind(entries: [inCurrent, temp], currentDirectoryPath: current)
        XCTAssertEqual(split.inCurrent, [inCurrent])
        XCTAssertEqual(split.elsewhere, [temp])
    }

    func testSplitDoesNotMistakeASiblingFolderForCurrentData() {
        let current = "/app/currentdata"
        let sibling = "/app/currentdata_old/a.csv"
        let split = DataStorageManagerLogic.splitLeftBehind(entries: [sibling], currentDirectoryPath: current)
        XCTAssertEqual(split.inCurrent, [])
        XCTAssertEqual(split.elsewhere, [sibling])
    }

    func testRelativeNameCountsAsCurrentData() {
        // older tests and code add bare names (see LeftBehindFilesTests.testRelativeNameMatches)
        let split = DataStorageManagerLogic.splitLeftBehind(entries: ["a_accel_1.csv"], currentDirectoryPath: "/app/currentdata")
        XCTAssertEqual(split.inCurrent, ["a_accel_1.csv"])
        XCTAssertEqual(split.elsewhere, [])
    }

    // MARK: orphan cleanup spares a recording waiting for its move

    func testOrphanSelectionSkipsRecordingsWaitingForARetry() {
        let listing = ["abc_voiceRecording_s1_5.mp4", "abc_voiceRecording_s1_6.mp4", "FFFFFFFF-0000-1111-2222-333333333333.wav"]
        let waiting = ["/var/tmp/abc_voiceRecording_s1_5.mp4"]
        XCTAssertEqual(
            AudioRecordingLogic.orphanRecordingNames(inListing: listing, waitingForMove: waiting),
            ["abc_voiceRecording_s1_6.mp4", "FFFFFFFF-0000-1111-2222-333333333333.wav"])
    }

    func testOrphanSelectionWithNothingWaitingIsUnchanged() {
        let listing = ["abc_voiceRecording_s1_5.mp4", "notes.txt"]
        XCTAssertEqual(AudioRecordingLogic.orphanRecordingNames(inListing: listing, waitingForMove: []),
                       AudioRecordingLogic.orphanRecordingNames(inListing: listing))
    }
}
