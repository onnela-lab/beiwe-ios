import XCTest
@testable import Beiwe2

// P5 layer 2, gaps BU1 to BU3 (human_text/p5-upload-folder-audit.md, "Gaps found"). BU1 and BU2 are fixed (mBU12): their
// tests assert the fixed behavior. BU3 is still a known gap: its test PASSES on today's code and pins today's behavior;
// the day it is fixed its asserts must flip, not the test be deleted.

final class UploadFolderKnownGapTests: UploadFolderTestCase {
    private func leftBehind() -> [String] {
        LEFT_BEHIND_FILES_LOCK.lock(); defer { LEFT_BEHIND_FILES_LOCK.unlock() }
        return LEFT_BEHIND_FILES
    }

    // MARK: BU1: moveUnknownJunkToUpload must leave a file a live store still owns (fixed, mBU12)

    /// ios_log: the store has an open file, `moveUnknownJunkToUpload` (run on a settings change) skips it, the next
    /// row lands in the same file, and the owner's retire moves it once.
    func testFixed_BU1_openIosLogFileIsNotMovedAndLaterRowStillReachesTheUploadedFile() throws {
        UploadStudy.seed()
        let log = AppEventManager.sharedInstance
        XCTAssertTrue(log.initCollecting())
        log.logAppEvent(event: "bu1_row1")
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "ios_log").first, "open file expected")

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()  // the settings-change path
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [name], "BU1: the open file stays in currentdata/")
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [], "BU1: ...so nothing sits in uploaddata/ while open")

        log.logAppEvent(event: "bu1_row2")
        log.createNewFile()  // the owner retires its file

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "BU1: exactly one file, no duplicate")
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        XCTAssertTrue(leftBehind().isEmpty, "BU1: the retire needed no left-behind entry: \(leftBehind())")
        let lines = csvLines(name)
        XCTAssertTrue(lines.contains { $0.contains("bu1_row1") } && lines.contains { $0.contains("bu1_row2") }, "both rows: \(lines)")
    }

    /// The loss path: before the fix an upload pass could send the moved file (server 200 deletes it) while the owner
    /// still wrote to it. Now nothing is in uploaddata/ to be sent early, and no row is lost.
    func testFixed_BU1_anUploadPassCannotTakeTheOpenFileSoNoRowIsLost() throws {
        UploadStudy.seed()
        let log = AppEventManager.sharedInstance
        XCTAssertTrue(log.initCollecting())
        log.logAppEvent(event: "bu1_row1")
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "ios_log").first)
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        for sent in UploadFolders.names(UploadFolders.upload) {  // what a 200 answer does to every file the pass found
            try FileManager.default.removeItem(at: UploadFolders.upload.appendingPathComponent(sent))
        }

        log.logAppEvent(event: "bu1_row2")
        log.createNewFile()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "BU1: the file reaches uploaddata/ with row 2")
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        XCTAssertTrue(leftBehind().isEmpty)
        XCTAssertTrue(csvLines(name).contains { $0.contains("bu1_row2") })
    }

    /// Survey timings: the presenter's open timings file is skipped the same way; one file, header + both rows.
    func testFixed_BU1_openSurveyTimingsFileIsNotMovedAndKeepsBothRows() throws {
        let study = UploadStudy.seed(activeKeys: ["basic"])
        let surveyId = StressStudy.surveyId("basic")
        let active = try XCTUnwrap(study.activeSurveys[surveyId])
        let presenter = TrackingSurveyPresenter(surveyId: surveyId, activeSurvey: active, survey: try XCTUnwrap(active.survey))
        presenter.addTimingsEvent("bu1_row1", question: nil)
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "surveyTimings", surveyId: surveyId).first)

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [name], "BU1: open timings file stays in currentdata/")
        presenter.addTimingsEvent("bu1_row2", question: nil)
        presenter.closeSurvey()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name])
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        let lines = csvLines(name)
        XCTAssertEqual(lines.count, 3, "BU1: header + both rows in the one file: \(lines)")
        XCTAssertTrue(leftBehind().isEmpty)
    }

    /// Survey screen open across two settings changes, with an ios_log store open too (what the real stop sequence
    /// leaves): one timings file in uploaddata/ with header + every row, none in currentdata/.
    func testFixed_BU1_settingsChangesDuringASurveyKeepOneTimingsFileWithAllRows() throws {
        let study = UploadStudy.seed(activeKeys: ["basic"])
        let surveyId = StressStudy.surveyId("basic")
        let active = try XCTUnwrap(study.activeSurveys[surveyId])
        XCTAssertTrue(AppEventManager.sharedInstance.initCollecting())
        let presenter = TrackingSurveyPresenter(surveyId: surveyId, activeSurvey: active, survey: try XCTUnwrap(active.survey))
        presenter.addTimingsEvent("row1", question: nil)
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        presenter.addTimingsEvent("row2", question: nil)
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        presenter.addTimingsEvent("row3", question: nil)
        presenter.closeSurvey()

        let timings = UploadFolders.files(UploadFolders.upload, stream: "surveyTimings", surveyId: surveyId)
        XCTAssertEqual(timings.count, 1, "uploaddata/ holds \(UploadFolders.names(UploadFolders.upload))")
        XCTAssertEqual(UploadFolders.files(UploadFolders.current, stream: "surveyTimings", surveyId: surveyId), [])
        let lines = csvLines(try XCTUnwrap(timings.first))
        XCTAssertEqual(lines.count, 4, "header + 3 rows: \(lines)")
        XCTAssertTrue(leftBehind().isEmpty)
        AppEventManager.sharedInstance.createNewFile()
    }

    /// Replacing the ios_log store (`initCollecting` after a settings change) retires the old store's open file
    /// instead of leaving it open until the next launch.
    func testFixed_BU1_replacingTheIosLogStoreRetiresItsOpenFile() throws {
        UploadStudy.seed()
        let log = AppEventManager.sharedInstance
        XCTAssertTrue(log.initCollecting())
        log.logAppEvent(event: "bu1_row1")
        let name = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "ios_log").first)
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        XCTAssertTrue(log.initCollecting())  // the replacement
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "BU1: no orphaned open file in currentdata/")
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name])
        XCTAssertTrue(csvLines(name).contains { $0.contains("bu1_row1") })
        log.createNewFile()
    }

    /// Launch cleanup still works: a file with no live owner (crash leftover) is moved, a live store's file is not.
    func testFixed_BU1_launchCleanupStillMovesFilesWithNoLiveOwner() throws {
        UploadStudy.seed()
        let live = DataStorageManager.sharedInstance.createStore("accel", headers: accelerometer_headers)
        live.store(["1", "unknown", "0.1", "0.2", "0.3"])
        let liveName = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "accel").first)
        let orphans = ["p6stress_gyro_1765300000001.csv", "p6stress_voiceRecording_x_1765300000002.mp4"]
        for name in orphans {
            XCTAssertTrue(FileManager.default.createFile(atPath: UploadFolders.current.appendingPathComponent(name).path,
                                                         contents: Data("x".utf8)))
        }

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), orphans.sorted(), "orphans moved")
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [liveName], "the live store's file stays")
        live.reset()
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), (orphans + [liveName]).sorted())
    }

    // MARK: BU2: audio move has a retry (fixed, mBU12)

    private func openRecording() -> EncryptedStorage {
        let type = "voiceRecording_" + StressStudy.surveyId("basic")
        let encFile = DataStorageManager.sharedInstance.createEncryptedFile(type: type, suffix: ".mp4")
        encFile.open()
        encFile.write(Data(repeating: 9, count: 64) as NSData, writeLen: 64)
        return encFile
    }

    /// later tests need uploaddata/ back as a folder, whatever a failed test left in its place
    private func restoreUploadFolder() {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: UploadFolders.upload.path, isDirectory: &isDir), !isDir.boolValue {
            try? FileManager.default.removeItem(at: UploadFolders.upload)
        }
        DataStorageManager.sharedInstance.ensureDirectoriesExist()
    }

    /// `uploaddata/` is missing when the recording is closed: the folder is created and the file lands in it.
    func testFixed_BU2_audioCloseCreatesAMissingUploadFolderAndTheRecordingLands() throws {
        UploadStudy.seed()
        defer { restoreUploadFolder() }
        try FileManager.default.removeItem(at: UploadFolders.upload)

        let encFile = openRecording()
        encFile.close()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [encFile.filename.lastPathComponent], "BU2: recording uploaded")
        XCTAssertEqual(UploadFolders.tempNames(), [], "BU2: nothing left in temp")
        XCTAssertTrue(leftBehind().isEmpty)
    }

    /// The move keeps failing (uploaddata is a plain file here): no crash, the finished file stays in temp and is
    /// remembered; once the folder is back the next left-behind pass (run before every upload) moves it.
    func testFixed_BU2_audioMoveFailureIsRememberedAndRetriedByTheLeftBehindPass() throws {
        UploadStudy.seed()
        defer { restoreUploadFolder() }
        try FileManager.default.removeItem(at: UploadFolders.upload)
        XCTAssertTrue(FileManager.default.createFile(atPath: UploadFolders.upload.path, contents: Data("blocker".utf8)))

        let encFile = openRecording()
        encFile.close()  // before the fix: a lost file or a crash

        let name = encFile.filename.lastPathComponent
        XCTAssertEqual(UploadFolders.tempNames(), [name], "BU2: the finished file stays in temp")
        XCTAssertEqual(leftBehind(), [encFile.filename.path], "BU2: ...and is remembered for a retry")

        try FileManager.default.removeItem(at: UploadFolders.upload)  // the cause goes away
        DataStorageManager.sharedInstance.ensureDirectoriesExist()
        DataStorageManager.sharedInstance.moveLeftBehindFilesToUpload()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "BU2: the retry moved it")
        XCTAssertEqual(UploadFolders.tempNames(), [])
        XCTAssertTrue(leftBehind().isEmpty, "BU2: entry dropped after the move")
    }

    /// The launch cleanup of temp recordings spares a finished recording that waits for its retry and still deletes
    /// the others.
    func testFixed_BU2_orphanCleanupSkipsARecordingWaitingForItsRetry() throws {
        UploadStudy.seed()
        defer { restoreUploadFolder() }
        try FileManager.default.removeItem(at: UploadFolders.upload)
        XCTAssertTrue(FileManager.default.createFile(atPath: UploadFolders.upload.path, contents: Data("blocker".utf8)))
        let encFile = openRecording()
        encFile.close()
        let waiting = encFile.filename.lastPathComponent
        let other = UploadFolders.temp.appendingPathComponent("p6stress_voiceRecording_other_1765300000009.mp4")
        XCTAssertTrue(FileManager.default.createFile(atPath: other.path, contents: Data("x".utf8)))

        AudioRecordingCleanup.removeOrphans(launchedAt: .distantFuture)  // everything old counts as a leftover
        BACKGROUND_DEVICE_INFO_QUEUE.sync {}  // the cleanup runs on this serial queue: wait for it

        XCTAssertEqual(UploadFolders.tempNames(), [waiting], "BU2: only the recording waiting for a retry survives")
        XCTAssertEqual(leftBehind(), [encFile.filename.path])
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
