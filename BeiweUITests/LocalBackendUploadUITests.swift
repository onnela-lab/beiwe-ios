import XCTest

/// Survey answers, survey timings, audio and power state against a real backend running on this Mac (P5 layer 3).
/// Self-skipping: runs only when /tmp/beiwe-local-backend.json exists and its server answers, so the normal suite
/// is unchanged. The file is written by whoever starts the local backend (recipe: llm/fake-study.md "Local backend
/// run"): {"url": "http://127.0.0.1:8099", "patientId": "...", "publicKey": "<base64 DER of the server's participant
/// key>", "storeDir": "<optional: the server's S3 stand-in folder for the study>"}. The server must hold the private
/// half of that key (it decrypts every upload), so the test cannot use its own fixture key. The runner env does not
/// reach the test (uij forwards only two variables), hence the fixed file path. Simulator only.

private struct LocalBackend {
    static let configPath = "/tmp/beiwe-local-backend.json"
    let url: String, patientId: String, publicKey: String, storeDir: String?

    /// nil unless the config file exists and the server gives any HTTP reply within 3 s.
    static func load() -> LocalBackend? {
        guard let data = FileManager.default.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let url = json["url"], let pid = json["patientId"], let key = json["publicKey"],
              let target = URL(string: url) else { return nil }
        let done = DispatchSemaphore(value: 0)
        var reply = false
        var request = URLRequest(url: target)
        request.timeoutInterval = 3
        URLSession.shared.dataTask(with: request) { _, response, _ in
            reply = response != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 4)
        return reply ? LocalBackend(url: url, patientId: pid, publicKey: key, storeDir: json["storeDir"]) : nil
    }

    /// Server store files whose path holds `needle` (form `<patient>/<stream>/<survey id>/<ms>.<ext>[.zst]`).
    func storeFiles(containing needle: String, since: Int64 = 0) -> [String] {
        guard let dir = storeDir, let walker = FileManager.default.enumerator(atPath: dir) else { return [] }
        return (walker.allObjects as? [String] ?? []).filter { path in
            guard path.contains(needle), !path.hasPrefix("keys/") else { return false }
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension  // "<ms>.csv" for ".csv.zst"
            return (Int64((stem as NSString).deletingPathExtension) ?? Int64(stem) ?? 0) >= since
        }
    }
}

private func surveyId(_ key: String) -> String {
    Fixtures.survey(key)["_id"] as! String
}

/// Polls; a step line every 20 s keeps the run guard (kills a run silent for 60 s) from seeing a long wait as a hang.
private func waitUntil(_ label: String, timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let start = Date()
    let deadline = start.addingTimeInterval(timeout)
    var nextLine = start.addingTimeInterval(20)
    while !condition() {
        if Date() >= deadline { return false }
        if Date() >= nextLine {
            XCTContext.runActivity(named: "waiting for \(label), \(Int(Date().timeIntervalSince(start))) s") { _ in }
            nextLine = Date().addingTimeInterval(20)
        }
        usleep(500_000)
    }
    return true
}

final class LocalBackendUploadUITests: SeededSurveyTestCase {
    private var backend: LocalBackend!

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("reads the app's data files, simulator only")
        #endif
        guard let local = LocalBackend.load() else { throw XCTSkip("no local backend at \(LocalBackend.configPath)") }
        backend = local
    }

    /// Seeds the study against the local server: its host, patient and public key; short upload and rotation times
    /// (the server's DeviceSettings carry the same, a refresh would else reset them); nextSurveyCheck far ahead so
    /// the survey refresh cannot replace the seeded survey with the server's (empty) list.
    private func launchLocal(surveys: [String], active: [String] = [], powerState: Bool = false) {
        var settings = Fixtures.json("study_settings") as! [String: Any]
        settings["client_public_key"] = backend.publicKey
        var device = settings["device_settings"] as! [String: Any]
        device["upload_data_files_frequency_seconds"] = 15
        device["create_new_data_files_frequency_seconds"] = 30
        device["power_state"] = powerState
        settings["device_settings"] = device
        launchSeeded(surveys: surveys, activeSurveyKeys: active, studyFields: [
            "patientId": backend.patientId,
            "customApiUrl": backend.url,
            "studySettings": settings,
            "nextSurveyCheck": Int64(Date().timeIntervalSince1970) + 3000,
        ])
    }

    /// Files of one stream still on the simulator (uploaddata and currentdata), made at or after `sinceMs`.
    private func leftOnPhone(_ stream: String, since: Int64) -> [String] {
        [AppFiles.Folder.upload, .current].flatMap { folder in
            AppFiles.streamFiles(folder, stream: stream, sinceMs: since).map { "\(folder.rawValue)/\($0)" }
        }
    }

    /// The stream's file(s) show up on the phone, then leave it (an upload pass got a 200) and show up in the
    /// server store (when storeDir is configured). Returns the file names seen on the phone.
    @discardableResult
    private func assertUploaded(stream: String, serverNeedle: String, since: Int64, timeout: TimeInterval = 150,
                                file: StaticString = #filePath, line: UInt = #line) -> [String] {
        var seen = Set<String>()
        // a short-lived file can be on the phone and gone between two polls (the timings file leaves in the same
        // pass as the answers file): the server's copy, made since the start, also proves it existed
        let gone = waitUntil("\(stream) to leave the phone", timeout: timeout) {
            let now = leftOnPhone(stream, since: since)
            seen.formUnion(now.map { ($0 as NSString).lastPathComponent })
            return now.isEmpty && (!seen.isEmpty || !backend.storeFiles(containing: serverNeedle, since: since).isEmpty)
        }
        AssertTrue(gone, "\(stream): seen on phone \(seen.sorted()), still there \(leftOnPhone(stream, since: since))",
                   file: file, line: line)
        if backend.storeDir != nil {
            let arrived = waitUntil("\(stream) in the server store", timeout: 30) {
                !backend.storeFiles(containing: serverNeedle, since: since).isEmpty
            }
            AssertTrue(arrived, "\(stream): nothing new in the server store for \(serverNeedle)", file: file, line: line)
            NSLog("LB \(stream) server: \(backend.storeFiles(containing: serverNeedle, since: since))")
        }
        NSLog("LB \(stream) phone files: \(seen.sorted())")
        return seen.sorted()
    }

    // the real finish path of a tracking survey writes the answers file and the timings file; both must upload
    func testSurveyAnswersAndTimingsReachTheServer() {
        let scenario = Fixtures.scenario("basic_all_question_types")
        let start = AppFiles.nowMs()
        launchLocal(surveys: ["basic"])
        openSurvey("basic")
        _ = walkSurvey("basic", answers: scenario["answers"] as! [String: [String: Any]])
        finishSurvey()

        let sid = surveyId("basic")
        assertUploaded(stream: "surveyAnswers_\(sid)", serverNeedle: "/surveyAnswers/\(sid)/", since: start)
        assertUploaded(stream: "surveyTimings_\(sid)", serverNeedle: "/surveyTimings/\(sid)/", since: start)
    }

    // a saved audio recording goes to uploaddata and from there to the server as .mp4
    func testSavedAudioReachesTheServer() {
        let start = AppFiles.nowMs()
        launchLocal(surveys: ["audio_one_time"], active: ["audio_one_time"])  // one-time: needs an ActiveSurvey
        openSurvey("audio_one_time")
        AssertTrue(app.buttons["Record"].appears(timeout: 10), "no Record button; screen:\n\(app.debugDescription)")
        app.buttons["Record"].tap()
        AssertTrue(app.buttons["Stop"].appears(timeout: 10), "recording did not start")
        sleep(2)
        app.buttons["Stop"].tap()
        AssertTrue(app.buttons["Save"].appears(timeout: 10), "no Save after recording")
        app.buttons["Save"].tap()
        AssertTrue(surveyCell("audio_one_time").waitUntilGone(timeout: 15), "audio survey still listed after Save")

        let sid = surveyId("audio_one_time")
        let names = assertUploaded(stream: "voiceRecording_\(sid)", serverNeedle: "/voiceRecording/\(sid)/", since: start)
        AssertTrue(names.allSatisfy { $0.hasSuffix(".mp4") }, "audio file names: \(names)")
    }

    // One cheap try: PowerStateManager writes a row on battery changes (the simulator's never change) and on
    // protected-data lock events (the simulator has no passcode, so probably none). No file = skipped with the
    // reason, never a faked one.
    func testPowerStateLockEventReachesTheServer() throws {
        let start = AppFiles.nowMs()
        launchLocal(surveys: ["basic"], powerState: true)
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        sleep(5)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(3)
        XCUIDevice.shared.press(.home)  // wakes the screen
        sleep(3)
        app.activate()
        let seen = waitUntil("a powerState file", timeout: 45) { !leftOnPhone("powerState", since: start).isEmpty }
        try XCTSkipUnless(seen, "no powerState file after a lock and wake: the simulator sends no protected-data event")
        assertUploaded(stream: "powerState", serverNeedle: "/powerState/", since: start)
    }
}
