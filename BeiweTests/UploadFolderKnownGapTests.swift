import XCTest
@testable import Beiwe2

// P5 layer 2, known gaps BU1 to BU3 (human_text/p5-upload-folder-audit.md, "Gaps found"). Each test PASSES on
// today's code and pins today's behavior. The day a gap is fixed its test must flip: change the asserts then, do
// not delete the test.

final class UploadFolderKnownGapTests: UploadFolderTestCase {
    private func leftBehind() -> [String] {
        LEFT_BEHIND_FILES_LOCK.lock(); defer { LEFT_BEHIND_FILES_LOCK.unlock() }
        return LEFT_BEHIND_FILES
    }

    private func lineCount(_ name: String) -> Int { csvLines(name).count }

    // MARK: BU1: moveUnknownJunkToUpload moves a file that a live store still has open

    /// ios_log: the store has an open file, `moveUnknownJunkToUpload` (run on a settings change) moves it, the next
    /// row still lands in the moved file (same inode), and the retire at the end cannot move it again.
    /// The day the gap is fixed this test must flip: the open file stays in currentdata/ until its owner retires it.
    func testKnownGap_BU1_openIosLogFileIsMovedAndLaterRowStillWrittenToIt() throws {
        UploadStudy.seed()
        let log = AppEventManager.sharedInstance
        XCTAssertTrue(log.initCollecting())
        log.logAppEvent(event: "bu1_row1")
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "ios_log").first, "open file expected")

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()  // the settings-change path
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "BU1: the open file left currentdata/")
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "BU1: ...and sits in uploaddata/ while open")

        log.logAppEvent(event: "bu1_row2")  // the owner keeps its handle: the row goes to the moved file
        XCTAssertTrue(csvLines(name).contains { $0.contains("bu1_row2") }, "BU1: later row lands in the moved file")

        log.createNewFile()  // retire: moves current/<name> (gone) onto upload/<name> (exists): fails, 10 retries
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "BU1: still exactly one file, no duplicate")
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        XCTAssertTrue(leftBehind().contains { $0.hasSuffix("/" + name) }, "BU1: the failed retire lists a path that is not there")
    }

    /// The loss path: an upload pass sends the moved file (server 200 deletes it) before the owner is done.
    /// Later rows go to the deleted file and nothing reaches uploaddata/.
    /// The day the gap is fixed this test must flip: the rows must not be lost.
    func testKnownGap_BU1_rowsAfterTheMovedFileWasDeletedAreLost() throws {
        UploadStudy.seed()
        let log = AppEventManager.sharedInstance
        XCTAssertTrue(log.initCollecting())
        log.logAppEvent(event: "bu1_row1")
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "ios_log").first)
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        try FileManager.default.removeItem(at: UploadFolders.upload.appendingPathComponent(name))  // what a 200 answer does

        log.logAppEvent(event: "bu1_row2")
        log.createNewFile()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [], "BU1: row 2 is nowhere: the file is gone")
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        XCTAssertTrue(leftBehind().contains { $0.hasSuffix("/" + name) }, "BU1: only a left-behind entry for a file that does not exist")
        // the list entry is dropped, not retried forever
        DataStorageManager.sharedInstance.moveLeftBehindFilesToUpload()
        XCTAssertFalse(leftBehind().contains { $0.hasSuffix("/" + name) })
    }

    /// Survey timings: the presenter's open timings file is moved the same way by the settings-change call.
    /// The day the gap is fixed this test must flip.
    func testKnownGap_BU1_openSurveyTimingsFileIsMovedAndLaterRowStillWrittenToIt() throws {
        let study = UploadStudy.seed(activeKeys: ["basic"])
        let surveyId = StressStudy.surveyId("basic")
        let active = try XCTUnwrap(study.activeSurveys[surveyId])
        let presenter = TrackingSurveyPresenter(surveyId: surveyId, activeSurvey: active, survey: try XCTUnwrap(active.survey))
        presenter.addTimingsEvent("bu1_row1", question: nil)
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "surveyTimings", surveyId: surveyId).first)

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "BU1: open timings file left currentdata/")
        presenter.addTimingsEvent("bu1_row2", question: nil)
        presenter.closeSurvey()  // retire fails the same way

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name])
        let lines = csvLines(name)
        XCTAssertEqual(lines.count, 3, "BU1: header + both rows in the moved file: \(lines)")
        XCTAssertTrue(leftBehind().contains { $0.hasSuffix("/" + name) })
    }

    // MARK: BU2: audio move has no retry

    /// `uploaddata/` is missing when the recording is closed. `close_actual` only prints; the finished file stays in
    /// the temp dir and nothing reaches uploaddata/ (the next launch's `removeOrphans` deletes it, GH87).
    /// The day the gap is fixed this test must flip: the recording must reach uploaddata/.
    func testKnownGap_BU2_audioMoveFailureLeavesTheFileInTempAndNothingUploaded() throws {
        UploadStudy.seed()
        defer { DataStorageManager.sharedInstance.ensureDirectoriesExist() }  // later tests need the folder back
        try FileManager.default.removeItem(at: UploadFolders.upload)

        let type = "voiceRecording_" + StressStudy.surveyId("basic")
        let encFile = DataStorageManager.sharedInstance.createEncryptedFile(type: type, suffix: ".mp4")
        encFile.open()
        encFile.write(Data(repeating: 9, count: 64) as NSData, writeLen: 64)
        encFile.close()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [], "BU2: no uploaddata/ folder, nothing uploaded")
        XCTAssertFalse(FileManager.default.fileExists(atPath: UploadFolders.upload.path))
        XCTAssertEqual(UploadFolders.tempNames(), [encFile.filename.lastPathComponent], "BU2: the finished file stays in temp")
        XCTAssertTrue(leftBehind().isEmpty, "BU2: no left-behind entry, so no retry either")
    }

    // MARK: BU3: a failed move in moveUnknownJunkToUpload is forgotten

    /// A same-named file is already in uploaddata/: the junk move fails silently, the file stays in currentdata/,
    /// nothing remembers it (no left-behind entry), and a second call changes nothing.
    /// The day the gap is fixed this test must flip: the file must be remembered or moved.
    func testKnownGap_BU3_sameNamedFileInUploadMakesTheJunkMoveFailAndNothingRemembersIt() throws {
        UploadStudy.seed()
        let name = "p6stress_accel_1765300000000.csv"
        let current = UploadFolders.current.appendingPathComponent(name)
        let upload = UploadFolders.upload.appendingPathComponent(name)
        try Data("from currentdata".utf8).write(to: current)
        try Data("already in uploaddata".utf8).write(to: upload)

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()

        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [name], "BU3: the file stays in currentdata/")
        XCTAssertEqual(try String(contentsOf: current, encoding: .utf8), "from currentdata")
        XCTAssertEqual(try String(contentsOf: upload, encoding: .utf8), "already in uploaddata", "BU3: uploaddata/ copy untouched")
        XCTAssertTrue(leftBehind().isEmpty, "BU3: no left-behind entry: upload() never retries it")
        DataStorageManager.sharedInstance.moveLeftBehindFilesToUpload()  // what every upload pass runs first
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [name], "BU3: still there after a left-behind pass")
    }
}
