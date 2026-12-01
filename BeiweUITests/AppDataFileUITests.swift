import XCTest

/// What the app writes into its data files: answers, timings, audio (ws3 F tier). Simulator only: the runner reads
/// the app's container directly (AppDataFiles.swift); on a phone these tests skip.

private let notificationId = "uitest-notification-BS28"

private func surveyId(_ key: String) -> String {
    Fixtures.survey(key)["_id"] as! String
}

private func waitForLabel(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
    AssertTrue(app.staticTexts[label].waitForExistence(timeout: 10), "\"\(label)\" not shown; screen:\n\(app.debugDescription)",
               file: file, line: line)
}

private func tapBack(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let back = app.navigationBars.buttons["Back"].exists ? app.navigationBars.buttons["Back"] : app.buttons["Back"]
    AssertTrue(back.waitForExistence(timeout: 5), "no Back button; screen:\n\(app.debugDescription)", file: file, line: line)
    back.tap()
}

/// Record, wait, Stop: leaves the audio screen with Save / re-record showing.
private func recordAudio(_ app: XCUIApplication, seconds: UInt32, file: StaticString = #filePath, line: UInt = #line) {
    AssertTrue(app.buttons["Record"].waitForExistence(timeout: 10), "no Record button; screen:\n\(app.debugDescription)",
               file: file, line: line)
    app.buttons["Record"].tap()
    AssertTrue(app.buttons["Stop"].waitForExistence(timeout: 10), "recording did not start", file: file, line: line)
    sleep(seconds)
    app.buttons["Stop"].tap()
    AssertTrue(app.buttons["Save"].waitForExistence(timeout: 10), "no Save after recording", file: file, line: line)
}

private func audioNames(_ folder: AppFiles.Folder) -> Set<String> {
    Set(AppFiles.names(folder).filter { $0.hasSuffix(".mp4") || $0.hasSuffix(".wav") })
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
        AssertTrue(surveyCell("basic").waitForExistence(timeout: 20), "main screen did not load")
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

    // BS28 (A63, open bug): the notification id that delivered a survey belongs in its answers or timings file
    func testNotificationIdIsWrittenToAnswersOrTimings_BS28() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"], notificationIds: ["resume": notificationId])
        openSurvey("resume")
        _ = walkSurvey("resume", answers: ["rs-q1": ["type": "choice", "values": ["Red"]]])
        finishSurvey()

        let answers = streamLines("surveyAnswers_\(surveyId("resume"))", sinceMs: start)
        let timings = streamLines("surveyTimings_\(surveyId("resume"))", sinceMs: start)
        AssertTrue(answers != nil && timings != nil, "answers \(answers != nil), timings \(timings != nil); " +
                   "uploaddata \(AppFiles.names(.upload)), currentdata \(AppFiles.names(.current))")
        let all = (answers ?? []) + (timings ?? [])
        XCTExpectFailure("BS28: the notification id goes only to the app log (TrackingSurveyPresenter opened survey)") {
            AssertTrue(all.contains { $0.contains(notificationId) }, "\(notificationId) in neither file")
        }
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

    // GH87 (no decision yet): pins that an abandoned recording is deleted rather than kept or uploaded
    func testAbandonedAudioRecordingIsDeleted_currentBehavior_GH87() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        let before = audioNames(.tmp)
        recordAudio(app, seconds: 2)
        let recorded = audioNames(.tmp).subtracting(before)
        AssertEqual(recorded.count, 1, "want one new recording in tmp/; tmp: \(AppFiles.names(.tmp))")

        app.navigationBars.buttons["Cancel"].tap()
        let abandon = app.buttons["Abandon"]
        AssertTrue(abandon.waitForExistence(timeout: 5), "no Abandon choice; screen:\n\(app.debugDescription)")
        abandon.tap()
        AssertTrue(surveyCell("audio_one_time").waitForExistence(timeout: 10), "audio screen did not close")

        AssertTrue(audioNames(.tmp).isDisjoint(with: recorded), "temp recording kept: \(recorded)")
        let stream = "voiceRecording_\(surveyId("audio_one_time"))"
        let kept = AppFiles.streamFiles(.current, stream: stream, sinceMs: start)
            + AppFiles.streamFiles(.upload, stream: stream, sinceMs: start)
        AssertEqual(kept, [], "abandoned recording reached a data folder")
    }
}
