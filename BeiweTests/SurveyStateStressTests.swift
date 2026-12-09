import ObjectMapper
import XCTest
import BeiweCore
@testable import Beiwe2

/// P6 phase B: the real app paths behind Sentry KJ and KN, hammered from main, HEARTBEAT_QUEUE and background
/// queues at once under Thread Sanitizer (run with `xt`). No network: the study's server URL is
/// `StressStudy.serverUrl` (refused at once) and every persistent timer check is set so that no request is due.
///
/// Pass = no TSan report in the test's window (`TSanWindow.assertClean`) and a consistent final state.
/// A report outside survey state is not fixed here: the test carries `expectTSanRace` and the report text is saved.
final class SurveyStateStressTests: XCTestCase {
    private var tsan = TSanWindow()
    private let manager = StudyManager.sharedInstance
    private var delegate: AppDelegate { AppDelegate.sharedInstance() }

    private var stateBefore: NetworkState?

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        tsan = TSanWindow()
        // "on cellular" and uploads not allowed there: persistentTimerActions never starts upload() (that sends
        // requests); the upload-due branch still runs setNextUploadTime and the Study save
        stateBefore = NetworkAccessMonitor.setStateForTests(.cellular)
    }

    /// Seeds, then opens the TSan window: the seeding runs single-threaded and the app's own start-up threads
    /// (AppDelegate.firebaseLoop polls `real_study_loaded`) must not decide a test.
    private func seedStudy(activeKeys: [String] = [], uploadDue: Bool = false) -> Study {
        let study = StressStudy.seed(activeKeys: activeKeys, uploadDue: uploadDue)
        tsan = TSanWindow()
        return study
    }

    override func tearDown() {
        NetworkAccessMonitor.setStateForTests(stateBefore)
        manager.timerManager.stop_all_services()  // the app's own timer must not outlive the test
        manager.timerManager.areServicesRunning = false
        UPLOAD_DISPATCH_QUEUE.sync {}  // upload() passes queued by persistentTimerActions
        super.tearDown()
    }

    // MARK: worker bodies (each is one call the app makes from a callback or timer)

    private let oneTime = StressStudy.surveyId("one_time")

    /// UNUserNotificationCenter / push callbacks (AppDelegate ~198-202, ~318-322, handleSurveyNotification's first step).
    private func notificationDictCallback() {
        _ = delegate.getAndUpdateRecievedNotificationDictUUIDs(StressStudy.notificationDictJson)
    }

    /// Survey ids unpacked from a push, then looked up in the study.
    private func pushSurveyIdsUnpack() {
        _ = delegate.jsonToSurveyIdArray("[\"\(oneTime)\"]")
    }

    /// What `checkForNewSurveys`'s completion handler does after the download (also when the request failed).
    private func pushActivation() {
        _ = manager.activate_surveys(surveyIds: [oneTime], sentTime: 1,
                                     survey_ids_to_notification_uuids: [oneTime: ["p6-uuid-1", "p6-uuid-2"]])
        manager.updateActiveSurveys()
    }

    /// `ApiManager.setDefaultParameters`: reads the notification uuids and the active survey ids (every request does).
    private func requestParameters() {
        var parameters: [String: Any] = [:]
        ApiManager.sharedInstance.setDefaultParameters(&parameters)
    }

    /// The mutators TrackingSurveyPresenter ("finished" step) and AudioQuestionViewController (save) run.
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

    private func surveyReaders() {
        _ = manager.getActuallyActiveSurveyIds()
        _ = manager.getAllSurveyIds()
    }

    private func expectedUuidEntries(pushes: Int) -> Int { pushes * StressStudy.entriesPerPush }

    private func assertUuidHistory(_ study: Study, pushes: Int, file: StaticString = #filePath, line: UInt = #line) {
        let count = SurveyLock.with { study.surveyPushNotificationUUIDs?.count ?? 0 }
        XCTAssertEqual(count, expectedUuidEntries(pushes: pushes), "lost or duplicated notification uuid entries",
                       file: file, line: line)
    }

    // MARK: path 1: survey push (parts that need no request)

    /// Not covered: `handleSurveyNotification` itself and `checkForNewSurveys` (both start a request), the download's
    /// `study.surveys = newSurveys` replacement. Covered: notification dict + survey id unpack, the completion handler's
    /// activation (`activate_surveys`, `updateActiveSurveys`), and the reads `setDefaultParameters` does.
    func testPath1SurveyPushWithoutRequest() {
        expectTSanRace("P6-race-1", "setDefaultParameters reads Study app-state fields without the lock while Study.mapping (save) writes them")
        let study = seedStudy()
        let pushes = Counter()
        let pushOnQueue = DispatchQueue.global(qos: .utility)
        Stress.run(self, [
            .on(pushOnQueue, "notificationDict", copies: 2, pause: 300) { self.notificationDictCallback(); pushes.add() },
            .on(pushOnQueue, "idsUnpack", pause: 300) { self.pushSurveyIdsUnpack() },
            .on(DispatchQueue.global(qos: .default), "activation") { self.pushActivation() },
            .on(HEARTBEAT_QUEUE, "requestParameters", pause: 500) { self.requestParameters() },
            .main("updateActiveSurveys") { self.manager.updateActiveSurveys() },
        ])
        StressStudy.assertConsistent(study)
        let active = StressStudy.activeState(study)
        XCTAssertNotNil(active[oneTime], "pushed survey not active")
        XCTAssertEqual(SurveyLock.with { study.activeSurveys[self.oneTime]?.mostRecentNotificationUUIDs },
                       "p6-uuid-1,p6-uuid-2", "pushed survey lost its notification uuids")
        assertUuidHistory(study, pushes: pushes.count)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    // MARK: path 2: timer loop and BG task

    func testPath2TimerLoopAndBackgroundTask() {
        // 0 reports in the 4 runs so far; the race below shows in the sweep (same calls plus a concurrent save)
        expectTSanRace("P6-race-2", "nextSurveyCheck/nextUploadCheck read and written without the lock while Study.mapping (save) runs")
        let study = seedStudy(uploadDue: true)
        manager.timerManager.areServicesRunning = true  // runTimerServices does nothing useful while stopped
        let tick = Counter()
        let base = Date().timeIntervalSince1970
        Stress.run(self, [
            .main("runTimerServices") { self.manager.timerManager.runTimerServices() },
            .on(HEARTBEAT_QUEUE, "runAllBackgroundTasks", pause: 500) { runAllBackgroundTasks() },
            // a clock that jumps a day+ per call: the upload check is due every time, so every call saves the Study
            .on(DispatchQueue.global(qos: .utility), "persistentTimerActions", pause: 2000) {
                tick.add()
                self.manager.persistentTimerActions(Date(timeIntervalSince1970: base + Double(tick.count) * 100_000))
            },
        ])
        manager.timerManager.stop_all_services()
        UPLOAD_DISPATCH_QUEUE.sync {}
        StressStudy.assertConsistent(study)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    // MARK: path 3: notification-center callbacks

    func testPath3NotificationCenterCallbacks() {
        let study = seedStudy()
        let pushes = Counter()
        Stress.run(self, [
            .main("main", pause: 300) { self.notificationDictCallback(); pushes.add() },
            .on(HEARTBEAT_QUEUE, "heartbeat", pause: 300) { self.notificationDictCallback(); pushes.add() },
            .on(DispatchQueue.global(qos: .default), "background", copies: 3, pause: 300) {
                self.notificationDictCallback(); pushes.add()
            },
            .on(DispatchQueue.global(qos: .utility), "readers", pause: 2000) { self.requestParameters() },
        ])
        assertUuidHistory(study, pushes: pushes.count)
        StressStudy.assertConsistent(study)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    // MARK: path 4: survey completion

    /// No pushes here, so the end state is exact: the one-time survey is gone, the trigger survey stays completed,
    /// the always-available ones are present and reset.
    func testPath4SurveyCompletion() {
        let study = seedStudy(activeKeys: ["one_time"])
        let completions = Counter()
        Stress.run(self, [
            .main("completeAlwaysAvailable", pause: 200) { self.completeSurvey("basic"); completions.add() },
            .on(HEARTBEAT_QUEUE, "completeTriggerAndOneTime", pause: 200) {
                self.completeSurvey("trigger")
                self.completeSurvey("one_time")
            },
            .on(DispatchQueue.global(qos: .utility), "timerReaders", pause: 200) {
                self.manager.updateActiveSurveys()
                self.surveyReaders()
            },
        ])
        StressStudy.assertConsistent(study)
        let active = StressStudy.activeState(study)
        XCTAssertNil(active[oneTime], "completed one-time survey still active")
        XCTAssertEqual(active[StressStudy.surveyId("trigger")]?.isComplete, true, "completed trigger survey was reset")
        XCTAssertGreaterThan(completions.count, 0)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    /// AudioQuestionViewController.saveButtonPressed also does `currentStudy?.submittedAudioSurveys += 1` with no lock
    /// (the Study mapping reads it under the lock when any thread saves). Same line here; the controller itself is not run.
    func testPath4AudioCompletionCounter() {
        expectTSanRace("P6-race-4", "submittedAudioSurveys incremented without the lock (AudioQuestionViewController line) while a save maps it")
        let study = seedStudy(activeKeys: ["one_time"])
        let increments = Counter()
        Stress.run(self, [
            .main("audioSaveButton", pause: 300) {
                self.manager.currentStudy?.submittedAudioSurveys = (self.manager.currentStudy?.submittedAudioSurveys ?? 0) + 1
                increments.add()
            },
            .on(HEARTBEAT_QUEUE, "updateAndSave", pause: 300) { self.manager.updateActiveSurveys(true) },
        ])
        XCTAssertEqual(study.submittedAudioSurveys, increments.count, "lost increment of the audio counter")
        StressStudy.assertConsistent(study)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    // MARK: path 5: leave study / reload

    /// Between rounds only (no traffic during teardown / reload): each round seeds, hammers, checks, then ends the
    /// study with `stop` and reloads it (odd rounds: study back, active surveys unchanged) or drops the database
    /// first (even rounds: nothing to load). Not `leaveStudy`: it ended in `purgeStudies`, which purged every study
    /// twice (`queryAll` returned each document twice) and died in Recline._purge (P6-crash-1); fixed (BS1), covered
    /// by ReclineQueryTests and the consent-discard UI test, so this path keeps `stop` + reload.
    func testPath5StopAndReloadBetweenRounds() {
        expectTSanRace("P6-race-1", "setDefaultParameters reads Study app-state fields without the lock while Study.mapping (save) writes them")
        StressStudy.seed()
        tsan = TSanWindow()
        let rounds = Stress.seconds > 10 ? 40 : 4
        for round in 0..<rounds {
            var study = StressStudy.seed(activeKeys: round % 2 == 0 ? [] : ["one_time"])
            Stress.run(self, seconds: 0.4, [
                .on(HEARTBEAT_QUEUE, "updateActiveSurveys", pause: 300) { self.manager.updateActiveSurveys() },
                .on(DispatchQueue.global(qos: .utility), "requestParameters", pause: 500) { self.requestParameters() },
                .main("complete", pause: 300) { self.completeSurvey("basic") },
            ])
            StressStudy.assertConsistent(study)
            StressStudy.assertSavedAndReadBackEqual(study)
            manager.stop()
            XCTAssertNil(manager.currentStudy, "round \(round): study still loaded after stop")
            if round % 2 == 0 {
                Recline.shared.deleteDatabaseForUITests()
                Recline.shared.open()
                manager.loadDefaultStudy()
                XCTAssertNil(manager.currentStudy, "round \(round): a study loaded from an empty database")
            } else {
                manager.loadDefaultStudy()
                guard let reloaded = manager.currentStudy else {
                    XCTFail("round \(round): loadDefaultStudy found no study after stop")
                    continue
                }
                study = reloaded
                XCTAssertEqual(Set(StressStudy.activeState(study).keys),
                               Set(["basic", "numeric", "trigger", "one_time"].map(StressStudy.surveyId)),
                               "round \(round): active surveys changed over stop + reload")
            }
        }
        tsan.assertClean(test: self)
    }

    /// Exploratory: study torn down and reloaded on main while other threads only read survey state. No writers:
    /// a save after a purge would end in `fatalError("Failed to create or fetch ...")` (Recline._save, code read,
    /// not run). `currentStudy` reads and writes go through one lock, so this must be TSan-clean.
    func testPath5StopAndReloadDuringReads() {
        _ = seedStudy(activeKeys: ["one_time"])
        let reloads = Counter()
        Stress.run(self, [
            .on(DispatchQueue.global(qos: .utility), "surveyReaders", copies: 2, pause: 100) { self.surveyReaders() },
            .on(HEARTBEAT_QUEUE, "requestParameters", pause: 500) { self.requestParameters() },
            .main("stopAndReload", pause: 2000) {
                self.manager.stop()
                self.manager.loadDefaultStudy()
                reloads.add()
            },
        ])
        guard let study = manager.currentStudy else { return XCTFail("no study after the last reload") }
        XCTAssertGreaterThan(reloads.count, 0)
        StressStudy.assertConsistent(study)
        tsan.assertClean(test: self)
    }

    // MARK: sweep: timer loop + survey push + survey completion at once

    func testSweepTimerPushAndCompletionTogether() {
        expectTSanRace("P6-race-1/2", "Study app-state fields and nextSurveyCheck/nextUploadCheck read or written without the lock while Study.mapping (save) runs")
        let study = seedStudy(activeKeys: ["one_time"], uploadDue: true)
        manager.timerManager.areServicesRunning = true
        let pushes = Counter()
        let tick = Counter()
        let base = Date().timeIntervalSince1970
        Stress.run(self, [
            .main("runTimerServices") { self.manager.timerManager.runTimerServices() },
            .on(HEARTBEAT_QUEUE, "runAllBackgroundTasks", pause: 500) { runAllBackgroundTasks() },
            .on(DispatchQueue.global(qos: .utility), "persistentTimerActions", pause: 2000) {
                tick.add()
                self.manager.persistentTimerActions(Date(timeIntervalSince1970: base + Double(tick.count) * 100_000))
            },
            .on(DispatchQueue.global(qos: .default), "notificationDict", copies: 2, pause: 300) {
                self.notificationDictCallback(); pushes.add()
            },
            .on(DispatchQueue.global(qos: .default), "activation", pause: 200) { self.pushActivation() },
            .on(DispatchQueue.global(qos: .userInitiated), "completion", pause: 200) {
                self.completeSurvey("basic")
                self.completeSurvey("trigger")
                self.completeSurvey("one_time")
            },
            .on(DispatchQueue.global(qos: .background), "requestParameters", pause: 1000) { self.requestParameters() },
        ])
        manager.timerManager.stop_all_services()
        UPLOAD_DISPATCH_QUEUE.sync {}
        StressStudy.assertConsistent(study)
        assertUuidHistory(study, pushes: pushes.count)
        StressStudy.assertSavedAndReadBackEqual(study)
        tsan.assertClean(test: self)
    }

    // MARK: mBD21: the one static flag

    /// `real_study_loaded` is written by loadDefaultStudy / stop() and read by the AppDelegate.firebaseLoop poll and
    /// setupSentryTags from other threads. The seeding of the other tests runs before their TSan window, so this
    /// test hits the flag directly. Flag restored at the end.
    func testRealStudyLoadedReadWriteAcrossThreads_mBD21() {
        let original = StudyManager.real_study_loaded
        defer { StudyManager.real_study_loaded = original }
        tsan = TSanWindow()
        let writes = Counter()
        let seenLoaded = Counter()  // the read result is used, so the optimizer cannot drop the read
        Stress.run(self, [
            .main("flagWriter", pause: 100) {
                StudyManager.real_study_loaded = writes.count % 2 == 0
                writes.add()
            },
            .on(DispatchQueue.global(qos: .utility), "flagReaders", copies: 2, pause: 50) {
                if StudyManager.real_study_loaded { seenLoaded.add() }
            },
            .on(HEARTBEAT_QUEUE, "flagReader", pause: 50) {
                if StudyManager.real_study_loaded { seenLoaded.add() }
            },
        ])
        XCTAssertGreaterThan(writes.count, 0)
        tsan.assertClean(test: self)
    }
}
