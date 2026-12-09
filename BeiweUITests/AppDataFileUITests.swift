import XCTest

/// What the app writes into its data files: answers, timings, audio (ws3 F tier). Simulator only: the runner reads
/// the app's container directly (AppDataFiles.swift); on a phone these tests skip.

private let notificationId = "uitest-notification-BS28"

private func surveyId(_ key: String) -> String {
    Fixtures.survey(key)["_id"] as! String
}

private func waitForLabel(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
    AssertTrue(app.staticTexts[label].appears(timeout: 10), "\"\(label)\" not shown; screen:\n\(app.debugDescription)",
               file: file, line: line)
}

private func tapBack(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let back = app.navigationBars.buttons["Back"].exists ? app.navigationBars.buttons["Back"] : app.buttons["Back"]
    AssertTrue(back.appears(timeout: 5), "no Back button; screen:\n\(app.debugDescription)", file: file, line: line)
    back.tap()
}

/// Record, wait, Stop: leaves the audio screen with Save / re-record showing.
private func recordAudio(_ app: XCUIApplication, seconds: UInt32, file: StaticString = #filePath, line: UInt = #line) {
    AssertTrue(app.buttons["Record"].appears(timeout: 10), "no Record button; screen:\n\(app.debugDescription)",
               file: file, line: line)
    app.buttons["Record"].tap()
    AssertTrue(app.buttons["Stop"].appears(timeout: 10), "recording did not start", file: file, line: line)
    sleep(seconds)
    app.buttons["Stop"].tap()
    AssertTrue(app.buttons["Save"].appears(timeout: 10), "no Save after recording", file: file, line: line)
}

private func audioNames(_ folder: AppFiles.Folder) -> Set<String> {
    Set(AppFiles.names(folder).filter { $0.hasSuffix(".mp4") || $0.hasSuffix(".wav") })
}

/// Polls until the stream has `count` files in the folder (the partial is written when the screen closes).
private func waitForStreamFiles(_ folder: AppFiles.Folder, stream: String, sinceMs: Int64, count: Int,
                                timeout: TimeInterval = 10) -> [String] {
    var names: [String] = []
    _ = waitUntil(timeout: timeout) {
        names = AppFiles.streamFiles(folder, stream: stream, sinceMs: sinceMs)
        return names.count >= count
    }
    return names
}

private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline { return false }
        usleep(250_000)
    }
    return true
}

/// The audio upload file is binary (RSA key line, IV, AES body), so AppFiles.decryptedLines cannot read it;
/// size past the header (about 0.4 KB) is the readable check. A 2 s recording is far larger.
private let minEncryptedAudioBytes = 1024

private func fileSize(_ folder: AppFiles.Folder, _ name: String) -> Int {
    guard let dir = AppFiles.url(folder) else { return 0 }
    let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
    return (attrs?[.size] as? NSNumber)?.intValue ?? 0
}

/// Decrypted lines of the stream's newest file since `sinceMs` (upload folder first, then currentdata), waiting up to
/// 10 s for it to appear; nil if none.
private func streamLines(_ stream: String, sinceMs: Int64) -> [String]? {
    for _ in 0 ..< 20 {
        for folder in [AppFiles.Folder.upload, .current] {
            if let name = AppFiles.streamFiles(folder, stream: stream, sinceMs: sinceMs).last {
                return AppFiles.decryptedLines(folder, name)
            }
        }
        usleep(500_000)
    }
    return nil
}

final class AppDataFileUITests: SeededSurveyTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("the app's data files are readable only on the simulator")
        #endif
    }

    // every other test here reads the app's container; this fails first if a simulator update sandboxes the runner
    func testRunnerReadsAppDataFolders() {
        launchSeeded(surveys: ["basic"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        AssertTrue(AppFiles.container() != nil, "no data container for \(AppFiles.bundleId) next to \(NSHomeDirectory())")
        for folder in [AppFiles.Folder.current, .upload] {
            AssertTrue(FileManager.default.fileExists(atPath: AppFiles.url(folder)?.path ?? "/nonexistent"),
                       "no \(folder.rawValue) in \(AppFiles.container()?.path ?? "-")")
        }
    }

    // BS8 (A43, intended): an answer to a question that a later change hides stays in the answers file (port contract)
    func testAnswerHiddenByLaterChangeStaysInAnswersFile_BS8() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["hidden_answer"])
        openSurvey("hidden_answer")
        waitForLabel(app, "Show the follow-up question?")
        answer(["type": "choice", "values": ["Show it"]])
        tapForward()
        waitForLabel(app, "Follow-up: pick a fruit")
        answer(["type": "choice", "values": ["Apple"]])
        tapForward()
        waitForLabel(app, "End of hidden answer survey.")
        tapBack(app)
        waitForLabel(app, "Follow-up: pick a fruit")
        tapBack(app)
        waitForLabel(app, "Show the follow-up question?")
        answer(["type": "choice", "values": ["Hide it"]])
        tapForward()
        waitForLabel(app, "End of hidden answer survey.")  // h-q2 skipped now
        tapForward()
        waitForLabel(app, UIText.submitted)
        finishSurvey()

        guard let lines = streamLines("surveyAnswers_\(surveyId("hidden_answer"))", sinceMs: start) else {
            return XCTFail("no answers file since \(start); uploaddata: \(AppFiles.names(.upload))")
        }
        let row = lines.first { $0.hasPrefix("h-q2,") }
        AssertEqual(row?.components(separatedBy: ",").last, "Apple", "h-q2 row should keep its answer; file:\n\(lines.joined(separator: "\n"))")
    }

    // BS28 (fixed, option C): the survey's notification ids are one "notification ids" row in the timings file
    // (event is the last column, ids in the answer column 6, joined with ";"). Returns the timings lines.
    private func notificationIdsTimings(stored: String) -> [String] {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"], notificationIds: ["resume": stored])
        openSurvey("resume")
        _ = walkSurvey("resume", answers: ["rs-q1": ["type": "choice", "values": ["Red"]]])
        finishSurvey()

        guard let timings = streamLines("surveyTimings_\(surveyId("resume"))", sinceMs: start) else {
            XCTFail("no timings file since \(start); uploaddata \(AppFiles.names(.upload)), currentdata \(AppFiles.names(.current))")
            return []
        }
        return timings
    }

    func testNotificationIdsRowIsWrittenToTimings_BS28() {
        let timings = notificationIdsTimings(stored: notificationId)
        let rows = timings.filter { $0.hasSuffix(",notification ids") }
        AssertEqual(rows.count, 1, "one notification ids row; timings:\n\(timings.joined(separator: "\n"))")
        let cols = rows.first?.components(separatedBy: ",") ?? []
        AssertEqual(cols.count, 7, "row keeps 7 columns")
        AssertEqual(cols.count > 5 ? cols[5] : nil, notificationId, "ids in the answer column")
    }

    // the server joins several ids with ","; the row must show all of them without the csv delimiter
    func testSeveralNotificationIdsAreJoinedWithSemicolon_BS28() {
        let timings = notificationIdsTimings(stored: "uitest-id-a,uitest-id-b")
        let row = timings.first { $0.hasSuffix(",notification ids") }
        AssertEqual(row?.components(separatedBy: ",").dropFirst(5).first, "uitest-id-a;uitest-id-b",
                    "timings:\n\(timings.joined(separator: "\n"))")
    }

    // BD11 (fixed): the reachability file starts with exactly one `timestamp,event` row. The seeded launch is not the
    // fresh-registration reproducer (the old code wrote a first row on later launches too; ReachabilityRecordTests
    // covers that); this pins the row on the Mac's path, so the value may be wifi, cellular or unreachable.
    func testReachabilityFileStartsWithOneRow_BD11() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["basic"], deviceSettings: ["reachability": true])
        AssertTrue(surveyCell("basic").waitForExistence(timeout: 20), "main screen did not load")

        // line 1 is the CSV header, then one line per row
        let lines = streamLines("reachability", sinceMs: start)
        AssertTrue(lines != nil, "no reachability file; uploaddata \(AppFiles.names(.upload)), currentdata \(AppFiles.names(.current))")
        let rows = lines ?? []
        let fileNames = [AppFiles.Folder.upload, .current].flatMap { AppFiles.streamFiles($0, stream: "reachability", sinceMs: start) }
        AssertTrue(rows.first == "timestamp,event", "first line \(rows.first ?? "nil"), files \(fileNames)")
        let data = Array(rows.dropFirst())
        AssertTrue(data.count == 1, "expected exactly one row right after launch, got \(data)")
        let parts = (data.first ?? "").split(separator: ",").map(String.init)
        AssertTrue(parts.count == 2, "row not `timestamp,event`: \(data)")
        let ts = Int64(parts.first ?? "") ?? 0
        let end = AppFiles.nowMs()
        AssertTrue(ts >= start && ts <= end, "timestamp \(ts) outside launch window \(start)...\(end)")
        AssertTrue(["wifi", "cellular", "unreachable"].contains(parts.last ?? ""), "unknown state in \(data)")
    }

    // BD17 (fixed): several files wait, the host refuses every upload: the pass writes ONE "upload error" ios_log
    // row (count + first error), not one row per file. The first tick after launch runs the only pass (the seeded
    // study has no nextUploadCheck, the frequency is 3600 s), so one row in total is expected.
    func testFailingUploadPassWritesOneErrorRowWithCount_BD17() {
        if AppFiles.url(.upload) == nil {  // first run on a fresh simulator: the app creates its container
            launchSeeded(surveys: ["basic"])
            AssertTrue(surveyCell("basic").appears(timeout: 20), "first launch: main screen did not load")
            app.terminate()
        }
        guard let uploadDir = AppFiles.url(.upload) else { return XCTFail("no data container for \(AppFiles.bundleId)") }
        try? FileManager.default.createDirectory(at: uploadDir, withIntermediateDirectories: true)
        // stale csv from earlier tests (the app's own test container) would join the pass and blur the count
        for name in AppFiles.names(.upload) where name.hasSuffix(".csv") {
            try? FileManager.default.removeItem(at: uploadDir.appendingPathComponent(name))
        }
        let seeded = 8
        for i in 0 ..< seeded {  // any content: the upload fails before the server reads it
            let name = "uitest01_bd17waiting\(i)_\(AppFiles.nowMs() + Int64(i)).csv"
            XCTAssertTrue(FileManager.default.createFile(atPath: uploadDir.appendingPathComponent(name).path,
                                                         contents: Data("x\n".utf8)), "could not seed \(name)")
        }
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["basic"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")

        func errorRows() -> [[String]] {
            var rows: [[String]] = []
            for folder in [AppFiles.Folder.upload, .current] {
                for name in AppFiles.streamFiles(folder, stream: "ios_log", sinceMs: start) {
                    // ios_log columns: timestamp, launchId, memory, battery, event, msg, d1, ...
                    rows += (AppFiles.decryptedLines(folder, name) ?? []).map { $0.components(separatedBy: ",") }
                        .filter { $0.count > 5 && $0[4] == "upload error" }
                }
            }
            return rows
        }
        AssertTrue(waitUntil(timeout: 60) { !errorRows().isEmpty },
                   "no upload error row; seeded \(seeded); current \(AppFiles.names(.current)); upload \(AppFiles.names(.upload))")
        sleep(25)  // past two more main-loop ticks: a per-file writer would have added its rows by now
        let rows = errorRows()
        AssertEqual(rows.count, 1, "one row for the pass; rows:\n\(rows.map { $0.joined(separator: ",") }.joined(separator: "\n"))")
        let msg = rows.first?[5] ?? ""
        AssertTrue(msg.hasPrefix("upload errors: "), "row text without the count: \(msg)")
        let count = Int(msg.dropFirst("upload errors: ".count).prefix { $0.isNumber }) ?? 0
        // launch also rotates currentdata files into uploaddata after the seeding: bound by what waits after the pass
        let waiting = AppFiles.names(.upload).filter { $0.hasSuffix(".csv") }.count
        AssertTrue(count >= 2 && count <= waiting, "count \(count) not in 2...\(waiting) (csv files waiting after the pass, \(seeded) seeded); row: \(msg)")
        AssertTrue(msg.contains("failed; first: upload ERROR:"), "first error text missing: \(msg)")
    }

    // BDU1: a launch from a dead state (new process) uploads the files that wait at the first ticks, even when the
    // stored nextUploadCheck (set by the pass before the kill) is still ~50 min ahead. The host refuses uploads, so
    // the pass shows as an "upload error" ios_log row; without the fix no pass runs in the first minute.
    func testLaunchUploadsWaitingFilesDespiteFutureNextUploadCheck_BDU1() {
        if AppFiles.url(.upload) == nil {  // first run on a fresh simulator: the app creates its container
            launchSeeded(surveys: ["basic"])
            AssertTrue(surveyCell("basic").appears(timeout: 20), "first launch: main screen did not load")
            app.terminate()
        }
        guard let uploadDir = AppFiles.url(.upload) else { return XCTFail("no data container for \(AppFiles.bundleId)") }
        try? FileManager.default.createDirectory(at: uploadDir, withIntermediateDirectories: true)
        for i in 0 ..< 3 {  // any content: the upload fails before the server reads it
            let name = "uitest01_bdu1waiting\(i)_\(AppFiles.nowMs() + Int64(i)).csv"
            XCTAssertTrue(FileManager.default.createFile(atPath: uploadDir.appendingPathComponent(name).path,
                                                         contents: Data("x\n".utf8)), "could not seed \(name)")
        }

        let start = AppFiles.nowMs()
        let future = Int64(Date().timeIntervalSince1970) + 3000
        launchSeeded(surveys: ["basic"], studyFields: ["nextUploadCheck": future])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")

        func errorRows() -> [[String]] {
            var rows: [[String]] = []
            for folder in [AppFiles.Folder.upload, .current] {
                for name in AppFiles.streamFiles(folder, stream: "ios_log", sinceMs: start) {
                    rows += (AppFiles.decryptedLines(folder, name) ?? []).map { $0.components(separatedBy: ",") }
                        .filter { $0.count > 5 && $0[4] == "upload error" }
                }
            }
            return rows
        }
        // first tick is ~1.5 s after launch, then every 10 s: a pass is expected within a few ticks
        AssertTrue(waitUntil(timeout: 45) { !errorRows().isEmpty },
                   "no upload pass after a launch with nextUploadCheck 3000 s ahead; upload \(AppFiles.names(.upload))")
    }

    // BD4 (A27, fixed): a saved audio recording goes to the upload folder when it closes, not to currentdata/
    func testSavedAudioRecordingGoesToUploadFolder_BD4() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        recordAudio(app, seconds: 2)
        app.buttons["Save"].tap()
        AssertTrue(surveyCell("audio_one_time").waitUntilGone(timeout: 15), "audio survey still listed after Save")
        sleep(12)  // past one main-loop tick (10 s), so a mover in the loop would have run

        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let current = AppFiles.streamFiles(.current, stream: stream, sinceMs: start)
        let upload = AppFiles.streamFiles(.upload, stream: stream, sinceMs: start)
        AssertEqual(current.count + upload.count, 1, "want one recording; currentdata \(current), uploaddata \(upload)")
        AssertEqual(upload.count, 1, "recording not in uploaddata; currentdata \(current)")
    }

    // mBD16 (fixed): the saved audio file decrypts with the test private key to an MP4 container (AAC default)
    func testSavedAudioDecryptsToMp4Header_mBD16() throws {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        recordAudio(app, seconds: 2)
        app.buttons["Save"].tap()
        AssertTrue(surveyCell("audio_one_time").waitUntilGone(timeout: 15), "audio survey still listed after Save")
        sleep(12)  // past one main-loop tick, as in BD4, so the file is in uploaddata

        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let upload = AppFiles.streamFiles(.upload, stream: stream, sinceMs: start)
        AssertEqual(upload.count, 1, "want one recording in uploaddata; got \(upload)")
        let name = try XCTUnwrap(upload.first)
        let dir = try XCTUnwrap(AppFiles.url(.upload))
        let raw = try Data(contentsOf: dir.appendingPathComponent(name))

        let plain = try XCTUnwrap(AppFiles.decryptAudio(fileData: raw), "audio file did not decrypt: \(name)")
        let head = plain.prefix(16).map { String(format: "%02x", $0) }.joined()
        AssertTrue(plain.count > 1024, "decrypted audio only \(plain.count) bytes; head \(head)")
        func text(_ d: Data, _ from: Int) -> String { String(data: d.dropFirst(from).prefix(4), encoding: .isoLatin1) ?? "" }
        AssertEqual(text(plain, 4), "ftyp", "no MP4 header; head \(head)")
        NSLog("mBD16 decrypted \(plain.count) bytes, brand \(text(plain, 8)), head \(head)")

        // controls: the check can fail. CBC decrypts the head block from the head only, so a cut tail
        // must change the result (not the header) and a changed IV char (byte 6, inside "ftyp") the header.
        let cut = AppFiles.decryptAudio(fileData: raw.dropLast(4))
        AssertTrue(cut != plain, "ciphertext cut by 4 chars still decrypted to the same bytes")
        var badIV = raw
        let ivChar = try XCTUnwrap(raw.firstIndex(of: 0x0A)) + 1 + 8
        badIV[ivChar] = raw[ivChar] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        let wrong = AppFiles.decryptAudio(fileData: badIV)
        AssertTrue(wrong == nil || text(wrong ?? Data(), 4) != "ftyp", "changed IV still decrypted to an MP4 header")
    }

    // GH87 (fixed): Cancel after a take is kept and uploaded as a partial; only Save completes the survey
    func testCancelledAudioRecordingIsUploadedAndSurveyStaysListed_GH87() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        let before = audioNames(.tmp)
        recordAudio(app, seconds: 2)
        AssertEqual(audioNames(.tmp).subtracting(before).count, 1,
                    "want one new recording in tmp/; tmp: \(AppFiles.names(.tmp))")

        app.navigationBars.buttons["Cancel"].tap()
        assertClosedWithoutAskingAndKept(start: start, tmpBefore: before)
    }

    // GH87 (fixed): Cancel while the microphone is still running keeps what was recorded so far
    func testCancelWhileRecordingUploadsPartialRecording_GH87() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        let before = audioNames(.tmp)
        AssertTrue(app.buttons["Record"].appears(timeout: 10), "no Record button")
        app.buttons["Record"].tap()
        AssertTrue(app.buttons["Stop"].appears(timeout: 10), "recording did not start")
        sleep(2)

        app.navigationBars.buttons["Cancel"].tap()
        assertClosedWithoutAskingAndKept(start: start, tmpBefore: before)
    }

    // GH87 (fixed): a take thrown away with re-record is kept as its own partial file, the saved take is
    // the second file, and only that Save removes the survey
    func testReRecordKeepsEarlierTakeAsPartialFileAndSaveUploadsSecond_GH87() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        let before = audioNames(.tmp)
        recordAudio(app, seconds: 2)

        let reRecord = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "re-record")).firstMatch
        AssertTrue(reRecord.appears(timeout: 5), "no re-record button; screen:\n\(app.debugDescription)")
        reRecord.tap()
        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let first = waitForStreamFiles(.upload, stream: stream, sinceMs: start, count: 1)
        AssertEqual(first.count, 1, "re-record kept no partial; uploaddata \(AppFiles.names(.upload))")
        AssertFalse(surveyCell("audio_one_time").exists, "survey list shown during re-record")

        recordAudio(app, seconds: 2)
        app.buttons["Save"].tap()
        AssertTrue(surveyCell("audio_one_time").waitUntilGone(timeout: 15), "audio survey still listed after Save")
        let both = waitForStreamFiles(.upload, stream: stream, sinceMs: start, count: 2)
        AssertEqual(both.count, 2, "want the partial and the saved file; uploaddata \(AppFiles.names(.upload))")
        AssertEqual(AppFiles.streamFiles(.current, stream: stream, sinceMs: start), [], "recording left in currentdata")
        for name in both {
            AssertTrue(fileSize(.upload, name) > minEncryptedAudioBytes, "\(name) is \(fileSize(.upload, name)) bytes")
        }
        AssertTrue(audioNames(.tmp).subtracting(before).isEmpty, "temp recording left: \(AppFiles.names(.tmp))")
    }

    // GH87 (fixed): the unfinished recording a crash leaves in tmp/ is deleted at the next launch, and nothing
    // of it is uploaded
    func testRecordingLeftByCrashIsDeletedAtNextLaunch_GH87() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        let before = audioNames(.tmp)
        AssertTrue(app.buttons["Record"].appears(timeout: 10), "no Record button")
        app.buttons["Record"].tap()
        AssertTrue(app.buttons["Stop"].appears(timeout: 10), "recording did not start")
        sleep(2)
        let orphans = audioNames(.tmp).subtracting(before)
        AssertEqual(orphans.count, 1, "want one new recording in tmp/; tmp: \(AppFiles.names(.tmp))")

        app.terminate()  // no Stop, no Cancel: what a crash leaves
        AssertFalse(audioNames(.tmp).isDisjoint(with: orphans), "the kill already removed \(orphans)")
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        AssertTrue(surveyCell("audio_one_time").appears(timeout: 20), "main screen did not load")

        // cleanup runs on a background queue shortly after launch
        let gone = waitUntil(timeout: 15) { audioNames(.tmp).isDisjoint(with: orphans) }
        AssertTrue(gone, "crash leftover not deleted: \(orphans) still in tmp \(AppFiles.names(.tmp))")
        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let kept = AppFiles.streamFiles(.current, stream: stream, sinceMs: start)
            + AppFiles.streamFiles(.upload, stream: stream, sinceMs: start)
        AssertEqual(kept, [], "crash leftover reached a data folder")
    }

    /// Shared end of the Cancel tests: no question, audio screen closed, survey still listed, exactly one
    /// readable partial in uploaddata/, nothing new in tmp/.
    private func assertClosedWithoutAskingAndKept(start: Int64, tmpBefore: Set<String>,
                                                  file: StaticString = #filePath, line: UInt = #line) {
        AssertTrue(surveyCell("audio_one_time").appears(timeout: 10),
                   "audio screen did not close (or a question is up); screen:\n\(app.debugDescription)",
                   file: file, line: line)
        AssertFalse(app.buttons["Abandon"].exists, "Abandon choice shown", file: file, line: line)
        AssertEqual(app.alerts.count + app.sheets.count, 0, "a question is showing", file: file, line: line)

        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let upload = waitForStreamFiles(.upload, stream: stream, sinceMs: start, count: 1)
        let current = AppFiles.streamFiles(.current, stream: stream, sinceMs: start)
        AssertEqual(current.count + upload.count, 1, "want one recording; currentdata \(current), uploaddata \(upload)",
                    file: file, line: line)
        AssertEqual(upload.count, 1, "partial not in uploaddata; currentdata \(current)", file: file, line: line)
        AssertTrue(fileSize(.upload, upload.first ?? "") > minEncryptedAudioBytes,
                   "\(upload) is \(fileSize(.upload, upload.first ?? "")) bytes", file: file, line: line)
        AssertTrue(audioNames(.tmp).subtracting(tmpBefore).isEmpty, "temp recording left: \(AppFiles.names(.tmp))",
                   file: file, line: line)
    }
}
