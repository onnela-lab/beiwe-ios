import Alamofire
import BeiweCore
import ObjectMapper
import XCTest
@testable import Beiwe2

/// Survey download payloads the local server serves: the fixture surveys, a renamed copy, a copy without the
/// always-available "numeric" survey, and an empty list (every survey deleted on the server).
enum SurveyPayload {
    static let variantCount = 4

    static func surveys(_ variant: Int) -> [[String: Any]] {
        switch variant % variantCount {
        case 0: return StressStudy.allKeys.map(StressStudy.survey)
        case 1:
            return StressStudy.allKeys.map { key in
                var survey = StressStudy.survey(key)
                survey["name"] = "changed \(survey["name"] as? String ?? "")"
                return survey
            }
        case 2: return ["basic", "one_time", "trigger"].map(StressStudy.survey)
        default: return []
        }
    }

    static func json(_ variant: Int) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: surveys(variant)), encoding: .utf8)!
    }

    /// "id:name" per survey, sorted: one whole variant, never a mixture of two.
    static func signature(_ variant: Int) -> [String] {
        surveys(variant).map { "\($0["_id"] as! String):\($0["name"] as! String)" }.sorted()
    }
}

/// P6 phase C: the network part of the survey push path under Thread Sanitizer (run with `xt`): `handleSurveyNotification`,
/// `checkForNewSurveys` with its response handler, and `study.surveys = newSurveys`, against `LocalSurveyServer` on
/// 127.0.0.1. Timer-driven checks, pushes, responses (200 changed, 500, garbage, empty, slow), survey completion and
/// `stop()` + reload run at once. Uploads and device-settings checks stay off as in phase B.
///
/// Pass = no TSan report in the test's window, the server saw exactly the requests the test made (all on the survey
/// path), the Study holds one whole served survey list, the active surveys are consistent, the notification uuid
/// history is exact and the saved Study equals the re-read one.
final class SurveyPushNetworkStressTests: XCTestCase {
    private var tsan = TSanWindow()
    private let manager = StudyManager.sharedInstance
    private var delegate: AppDelegate { AppDelegate.sharedInstance() }
    private let server = LocalSurveyServer()
    private var stateBefore: NetworkState?
    private let oneTime = StressStudy.surveyId("one_time")

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        tsan = TSanWindow()
        XCTAssertTrue(server.start(), "local survey server did not start on 127.0.0.1")
        stateBefore = NetworkAccessMonitor.setStateForTests(.cellular)  // uploads never start
    }

    override func tearDown() {
        NetworkAccessMonitor.setStateForTests(stateBefore)
        manager.timerManager.stop_all_services()
        manager.timerManager.areServicesRunning = false
        UPLOAD_DISPATCH_QUEUE.sync {}
        Alamofire.SessionManager.default.session.getAllTasks { $0.forEach { $0.cancel() } }
        server.stop()
        ApiManager.sharedInstance.customApiUrl = StressStudy.serverUrl  // never anything but a dead local port
        super.tearDown()
    }

    // MARK: seeding, scripts, waiting

    /// Seeds the study (as in phase B), points it at the local server and opens the TSan window.
    @discardableResult
    private func seedStudy(activeKeys: [String] = [], nextSurveyCheck: Int64 = StressStudy.farFuture,
                           openWindow: Bool = true) -> Study {
        let study = StressStudy.seed(activeKeys: activeKeys)
        study.customApiUrl = server.url
        study.nextSurveyCheck = nextSurveyCheck
        Recline.shared.save(study)
        manager.setApiCredentials()
        if openWindow { tsan = TSanWindow() }
        return study
    }

    /// Every reply is a full download: variant by request index.
    private func scriptAllChanging(delay: TimeInterval = 0) {
        server.setScript { LocalSurveyServer.Reply.json(SurveyPayload.json($0), delay: delay) }
    }

    /// 200 with changed surveys, 500, garbage, empty body, slow 200, empty list, ... by request index.
    private func scriptMixed() {
        server.setScript { index in
            switch index % 9 {
            case 1: return .json("server error", status: 500)
            case 2: return .json("<html>not json{")
            case 3: return .json("")
            case 4: return .json(SurveyPayload.json(index), delay: 0.2)  // lands while the main loop works
            case 5: return .json("[]", delay: 0.05)
            // not a JSON object body ("{...}"): ObjectMapper wraps it as one Survey without an id and activate_surveys
            // dies on `survey.surveyId!` (StudyManager.swift:527, P6-crash-2): not served here, reported instead
            case 6: return .json("null")
            case 7: return .json("gone", status: 404)
            default: return .json(SurveyPayload.json(index))
            }
        }
    }

    private func outstandingUrlTasks() -> Int {
        let done = DispatchSemaphore(value: 0)
        let count = Counter()
        Alamofire.SessionManager.default.session.getAllTasks { count.add($0.count); done.signal() }
        return done.wait(timeout: .now() + 2) == .success ? count.count : -1
    }

    /// Spins the main run loop (response handlers run on main) until the server has the expected requests and has
    /// answered all, no URL task is left, then a little longer so the last handlers finish.
    private func waitForQuiet(expectedSurveyRequests: Int?, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(40)
        var quiet = false
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let received = server.requestCount
            if let expected = expectedSurveyRequests, server.surveyRequestCount < expected { continue }
            if server.repliedCount >= received && outstandingUrlTasks() == 0 { quiet = true; break }
        }
        if !quiet { XCTFail("requests did not finish within 40 s (hang)", file: file, line: line) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }

    // MARK: pushes and readers

    private func pushInfo(ids: Bool, dict: Bool) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = ["sent_time": "2026-12-09T10:00:00Z"]
        info["survey_ids"] = ids ? "[\"\(oneTime)\"]" : "[]"
        if dict { info["survey_uuids_dict"] = StressStudy.notificationDictJson }
        return info
    }

    /// Counts what the test asked for: pushes that reached `handleSurveyNotification` (one request each) and the
    /// ones that carried a uuid dict (four history entries each).
    private final class PushLog {
        let calls = Counter()
        let dicts = Counter()
    }

    private func push(_ log: PushLog, ids: Bool, dict: Bool) {
        delegate.handleSurveyNotification(pushInfo(ids: ids, dict: dict))
        log.calls.add()
        if dict { log.dicts.add() }
    }

    private func readers() {
        _ = manager.getActuallyActiveSurveyIds()
        _ = manager.getAllSurveyIds()
        var parameters: [String: Any] = [:]
        ApiManager.sharedInstance.setDefaultParameters(&parameters)
    }

    private func completeSurvey(_ key: String) {
        let id = StressStudy.surveyId(key)
        guard let study = manager.currentStudy else { return }
        SurveyLock.with {
            guard let active = study.activeSurveys[id] else { return }
            active.rkAnswers = Data([1, 2, 3])
            active.bwAnswers["p6-question"] = "answer"
            active.isComplete = true
        }
        manager.updateActiveSurveys(true)
    }

    // MARK: final-state checks

    /// Waits for quiet, then: server saw exactly the expected survey requests and nothing else, the Study holds one
    /// whole served list, active surveys are consistent with that list, uuid history exact, Study saved = re-read.
    private func assertFinal(_ study: Study, requests: Int?, uuidPushes: Int?, file: StaticString = #filePath, line: UInt = #line) {
        waitForQuiet(expectedSurveyRequests: requests, file: file, line: line)
        if let requests = requests {
            XCTAssertEqual(server.surveyRequestCount, requests, "survey requests served differ from requests made", file: file, line: line)
        }
        XCTAssertEqual(server.requestCount, server.surveyRequestCount, "a request outside the survey endpoint", file: file, line: line)
        XCTAssertEqual(server.repliedCount, server.requestCount, "a request was not answered", file: file, line: line)

        let signature = SurveyLock.with { study.surveys.map { "\($0.surveyId ?? "nil"):\($0.name)" }.sorted() }
        let served = (0..<SurveyPayload.variantCount).map(SurveyPayload.signature)
        XCTAssertTrue(served.contains(signature), "Study.surveys is not one whole served list: \(signature)", file: file, line: line)

        // one single-threaded update, then the active surveys must fit the survey list
        manager.updateActiveSurveys()
        let state = StressStudy.activeState(study)
        let surveyIds = Set(SurveyLock.with { study.surveys.compactMap { $0.surveyId } })
        for (id, entry) in state {
            XCTAssertTrue(surveyIds.contains(id), "active survey \(id) is not a survey of the study", file: file, line: line)
            XCTAssertTrue(entry.hasSurvey, "active survey \(id) lost its survey", file: file, line: line)
            XCTAssertTrue(entry.surveyIdMatchesKey, "active survey \(id) holds another survey", file: file, line: line)
        }
        for key in ["basic", "numeric"] where surveyIds.contains(StressStudy.surveyId(key)) {
            XCTAssertEqual(state[StressStudy.surveyId(key)], StressStudy.ActiveState(hasSurvey: true, surveyIdMatchesKey: true, isComplete: false),
                           "\(key) (always available) wrong after update", file: file, line: line)
        }
        if surveyIds.contains(StressStudy.surveyId("trigger")) {
            XCTAssertNotNil(state[StressStudy.surveyId("trigger")], "trigger survey missing", file: file, line: line)
        }
        if let pushes = uuidPushes {
            let count = SurveyLock.with { study.surveyPushNotificationUUIDs?.count ?? 0 }
            XCTAssertEqual(count, pushes * StressStudy.entriesPerPush, "lost or duplicated notification uuid entries", file: file, line: line)
        }
        StressStudy.assertSavedAndReadBackEqual(study, file: file, line: line)
    }

    // MARK: smoke

    /// One `checkForNewSurveys` round trip: the request reaches the server and the served surveys land in the Study.
    func testSmokeOneRoundTripReplacesSurveys() {
        let study = seedStudy()
        server.setScript { _ in .json(SurveyPayload.json(1)) }
        manager.checkForNewSurveys()
        waitForQuiet(expectedSurveyRequests: 1)
        XCTAssertEqual(server.surveyRequestCount, 1)
        XCTAssertEqual(server.requests.first?.path, LocalSurveyServer.surveyPath)
        XCTAssertTrue(server.requests.first?.body.contains("patient_id") ?? false, "request carries the default parameters")
        XCTAssertEqual(SurveyLock.with { study.surveys.map { "\($0.surveyId ?? "nil"):\($0.name)" }.sorted() },
                       SurveyPayload.signature(1), "served surveys not in Study.surveys")
        StressStudy.assertSavedAndReadBackEqual(study)
    }

    // MARK: (a) concurrent pushes

    /// N concurrent `handleSurveyNotification` calls with ids set and with empty ids, from main, HEARTBEAT_QUEUE
    /// and background threads; every reply a changed survey list.
    func testPathAConcurrentPushes() {
        expectTSanRace("P6-race-1", "setDefaultParameters (every request) reads Study app-state fields without the lock while Study.mapping (save) writes them; mBD18")
        let study = seedStudy()
        scriptAllChanging()
        let log = PushLog()
        let background = DispatchQueue.global(qos: .utility)
        Stress.run(self, [
            .main("pushIdsMain", pause: 40_000) { self.push(log, ids: true, dict: true) },
            .on(HEARTBEAT_QUEUE, "pushEmptyHeartbeat", pause: 40_000) { self.push(log, ids: false, dict: false) },
            .on(background, "pushIdsBackground", copies: 2, pause: 40_000) { self.push(log, ids: true, dict: true) },
            .on(DispatchQueue.global(qos: .default), "pushEmptyBackground", pause: 40_000) { self.push(log, ids: false, dict: false) },
        ])
        assertFinal(study, requests: log.calls.count, uuidPushes: log.dicts.count)
        tsan.assertClean(test: self)
    }

    // MARK: (b) timer-driven checks while pushes arrive

    /// `persistentTimerActions` with the survey check due on every call (a clock that jumps 100000 s per call) while
    /// pushes arrive and the app's own timer loop and background task run. The real-clock calls of the timer loop are
    /// never due (the first due call moves the next check 6 h ahead of the real clock), so requests = pushes + ticks.
    func testPathBTimerDrivenChecksWhilePushesArrive() {
        expectTSanRace("P6-race-1/2", "Study app-state fields, nextSurveyCheck and nextUploadCheck read or written without the lock while Study.mapping (save) runs; mBD18")
        let base = Date().timeIntervalSince1970
        let study = seedStudy(nextSurveyCheck: Int64(base) + 50_000)
        manager.timerManager.areServicesRunning = true
        scriptAllChanging()
        let log = PushLog()
        let ticks = Counter()
        Stress.run(self, [
            .main("pushIdsMain", pause: 40_000) { self.push(log, ids: true, dict: true) },
            .on(HEARTBEAT_QUEUE, "runAllBackgroundTasks", pause: 20_000) { runAllBackgroundTasks() },
            .on(DispatchQueue.global(qos: .utility), "persistentTimerActions", pause: 20_000) {
                ticks.add()
                self.manager.persistentTimerActions(Date(timeIntervalSince1970: base + Double(ticks.count) * 100_000))
            },
            .on(DispatchQueue.global(qos: .default), "pushEmptyBackground", pause: 40_000) { self.push(log, ids: false, dict: false) },
        ])
        manager.timerManager.stop_all_services()
        UPLOAD_DISPATCH_QUEUE.sync {}
        assertFinal(study, requests: log.calls.count + ticks.count, uuidPushes: log.dicts.count)
        tsan.assertClean(test: self)
    }

    // MARK: (c) responses racing

    /// 200 with changed surveys, 500, garbage, empty body, 404, a non-list JSON, an empty list and slow replies, while
    /// pushes arrive from three queues and the main loop runs `updateActiveSurveys` (the slow replies land in it).
    func testPathCMixedResponsesRace() {
        expectTSanRace("P6-race-1", "setDefaultParameters (every request) reads Study app-state fields without the lock while Study.mapping (save) writes them; mBD18")
        let study = seedStudy(activeKeys: ["one_time"])
        scriptMixed()
        let log = PushLog()
        Stress.run(self, [
            .main("updateActiveSurveys", pause: 1_000) { self.manager.updateActiveSurveys() },
            .on(HEARTBEAT_QUEUE, "pushIds", pause: 30_000) { self.push(log, ids: true, dict: true) },
            .on(DispatchQueue.global(qos: .utility), "pushEmpty", copies: 2, pause: 30_000) { self.push(log, ids: false, dict: false) },
            .on(DispatchQueue.global(qos: .default), "checkNoIds", pause: 30_000) {
                self.manager.checkForNewSurveys()
                log.calls.add()
            },
        ])
        assertFinal(study, requests: log.calls.count, uuidPushes: log.dicts.count)
        tsan.assertClean(test: self)
    }

    /// Responses land after `stop()` + `loadDefaultStudy()` (the handler holds the old Study object; its
    /// `updateActiveSurveys` runs on the new one). Rounds reload from the database, never from an empty one: an old
    /// Study saved into a purged database would end in `Recline._save`'s fatalError.
    func testPathCResponsesInFlightDuringStopAndReload() {
        expectTSanRace("P6-race-1", "setDefaultParameters (every request) reads Study app-state fields without the lock while Study.mapping (save) writes them; mBD18")
        seedStudy()
        let rounds = Stress.seconds > 10 ? 40 : 4
        var expected = 0
        for round in 0..<rounds {
            var study = seedStudy(activeKeys: round % 2 == 0 ? [] : ["one_time"], openWindow: round == 0)
            scriptAllChanging(delay: 0.25)
            let log = PushLog()
            for _ in 0..<5 {
                push(log, ids: true, dict: true)  // no wait: five requests in flight, answered 0.25 s later
            }
            expected += log.calls.count
            manager.stop()
            XCTAssertNil(manager.currentStudy, "round \(round): study still loaded after stop")
            manager.loadDefaultStudy()
            guard let reloaded = manager.currentStudy else {
                XCTFail("round \(round): loadDefaultStudy found no study after stop")
                continue
            }
            study = reloaded
            manager.setApiCredentials()
            Stress.run(self, seconds: 0.6, [  // the replies land in this window
                .main("updateActiveSurveys", pause: 500) { self.manager.updateActiveSurveys() },
                .on(DispatchQueue.global(qos: .utility), "readers", copies: 2, pause: 300) { self.readers() },
                .on(HEARTBEAT_QUEUE, "requestParameters", pause: 500) { self.readers() },
            ])
            waitForQuiet(expectedSurveyRequests: expected)
            XCTAssertEqual(server.surveyRequestCount, expected, "round \(round): requests served differ from requests made")
            // not saved-equals-re-read: the late replies saved the OLD Study object (with its uuid history) into the same
            // document after the reload, and a save of a nil field does not clear the key. What must hold: the stored
            // Study is whole (one served survey list) and the loaded one is consistent.
            let stored: [Study] = Recline.shared.queryAll()
            XCTAssertFalse(stored.isEmpty, "round \(round): study missing from the database")
            let storedSignature = stored.first.map { $0.surveys.map { "\($0.surveyId ?? "nil"):\($0.name)" }.sorted() } ?? []
            XCTAssertTrue((0..<SurveyPayload.variantCount).map(SurveyPayload.signature).contains(storedSignature),
                          "round \(round): stored Study.surveys is not one whole served list: \(storedSignature)")
            manager.updateActiveSurveys()
            for (id, entry) in StressStudy.activeState(study) {
                XCTAssertTrue(entry.hasSurvey && entry.surveyIdMatchesKey, "round \(round): active survey \(id) inconsistent")
            }
        }
        XCTAssertEqual(server.requestCount, server.surveyRequestCount, "a request outside the survey endpoint")
        tsan.assertClean(test: self)
    }

    // MARK: (d) study.surveys = newSurveys against readers and completion

    /// Every reply a (changing) full list, so the replacement runs on main at the rate of the requests, while
    /// readers (`getActuallyActiveSurveyIds`, `activate_surveys`, `updateActiveSurveys`, `setDefaultParameters`)
    /// and survey completion run on other threads.
    func testPathDSurveyReplacementVersusReadersAndCompletion() {
        expectTSanRace("P6-race-1", "setDefaultParameters (every request) reads Study app-state fields without the lock while Study.mapping (save) writes them; mBD18")
        let study = seedStudy(activeKeys: ["one_time"])
        scriptAllChanging()
        let log = PushLog()
        Stress.run(self, [
            .main("checkForNewSurveys", pause: 15_000) { self.manager.checkForNewSurveys(); log.calls.add() },
            .on(DispatchQueue.global(qos: .utility), "readers", copies: 2, pause: 200) { self.readers() },
            .on(DispatchQueue.global(qos: .default), "activation", pause: 200) {
                _ = self.manager.activate_surveys(surveyIds: [self.oneTime], sentTime: 1,
                                                  survey_ids_to_notification_uuids: [self.oneTime: ["p6-uuid-1", "p6-uuid-2"]])
                self.manager.updateActiveSurveys()
            },
            .on(HEARTBEAT_QUEUE, "updateActiveSurveys", pause: 300) { self.manager.updateActiveSurveys() },
            .on(DispatchQueue.global(qos: .userInitiated), "completion", pause: 300) {
                self.completeSurvey("basic")
                self.completeSurvey("trigger")
                self.completeSurvey("one_time")
            },
        ])
        assertFinal(study, requests: log.calls.count, uuidPushes: nil)
        tsan.assertClean(test: self)
    }

    // MARK: (e) sweep

    /// Everything at once: timer ticks with the check due, pushes (ids set and empty, with and without uuid dict) from
    /// main, HEARTBEAT_QUEUE and background queues, mixed replies, completion, readers.
    func testSweepNetworkTimerPushCompletionTogether() {
        expectTSanRace("P6-race-1/2", "Study app-state fields, nextSurveyCheck and nextUploadCheck read or written without the lock while Study.mapping (save) runs; mBD18")
        let base = Date().timeIntervalSince1970
        let study = seedStudy(activeKeys: ["one_time"], nextSurveyCheck: Int64(base) + 50_000)
        manager.timerManager.areServicesRunning = true
        scriptMixed()
        let log = PushLog()
        let ticks = Counter()
        let direct = Counter()
        Stress.run(self, [
            .main("pushIdsMain", pause: 40_000) { self.push(log, ids: true, dict: true) },
            .on(HEARTBEAT_QUEUE, "runAllBackgroundTasks", pause: 20_000) { runAllBackgroundTasks() },
            .on(DispatchQueue.global(qos: .utility), "persistentTimerActions", pause: 20_000) {
                ticks.add()
                self.manager.persistentTimerActions(Date(timeIntervalSince1970: base + Double(ticks.count) * 100_000))
            },
            .on(DispatchQueue.global(qos: .default), "pushIdsBackground", copies: 2, pause: 40_000) { self.push(log, ids: true, dict: true) },
            .on(DispatchQueue.global(qos: .default), "pushEmptyBackground", pause: 40_000) { self.push(log, ids: false, dict: false) },
            .on(DispatchQueue.global(qos: .userInitiated), "completion", pause: 300) {
                self.completeSurvey("basic")
                self.completeSurvey("trigger")
                self.completeSurvey("one_time")
            },
            .on(DispatchQueue.global(qos: .background), "readers", pause: 500) { self.readers() },
            .on(DispatchQueue.global(qos: .utility), "checkNoIds", pause: 40_000) {
                self.manager.checkForNewSurveys()
                direct.add()
            },
        ])
        manager.timerManager.stop_all_services()
        UPLOAD_DISPATCH_QUEUE.sync {}
        assertFinal(study, requests: log.calls.count + ticks.count + direct.count, uuidPushes: log.dicts.count)
        tsan.assertClean(test: self)
    }
}
