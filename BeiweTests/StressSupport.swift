import ObjectMapper
import XCTest
@testable import Beiwe2

// Shared pieces of the P6 phase B stress tests: Thread Sanitizer report window, thread driver, study seeding.

// MARK: - Thread Sanitizer report window

/// Reports of the running process land in `<log_path>.<pid>` (log_path comes from TSAN_OPTIONS, set by `xt`).
/// A window = the text TSan wrote since the window opened, so each test only sees its own reports.
/// TSan prints one report per distinct stack for the whole process: a race seen in an earlier test is not
/// repeated in a later one.
final class TSanWindow {
    private let file: String?
    private let start: UInt64
    private let reportDir: String?

    init() {
        let opts = ProcessInfo.processInfo.environment["TSAN_OPTIONS"] ?? ""
        let logPath = opts.split(separator: ":").compactMap { part -> String? in
            part.hasPrefix("log_path=") ? String(part.dropFirst("log_path=".count)) : nil
        }.first
        file = logPath.map { "\($0).\(getpid())" }
        reportDir = logPath.map { ($0 as NSString).deletingLastPathComponent }
        start = TSanWindow.size(of: file)
    }

    var configured: Bool { file != nil }

    private static func size(of path: String?) -> UInt64 {
        guard let path = path,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return 0 }
        return (attrs[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// TSan text written since the window opened ("" when none).
    func newText() -> String {
        guard let file = file, let handle = FileHandle(forReadingAtPath: file) else { return "" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: start)
        let data = handle.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func reportCount(in text: String) -> Int {
        text.components(separatedBy: "WARNING: ThreadSanitizer").count - 1
    }

    /// Saves the window's text to `<report dir>/../tsan-<test>.txt` (first frames and threads are in it).
    func save(text: String, test: String) -> String? {
        guard let dir = reportDir, !text.isEmpty else { return nil }
        let clean = test.replacingOccurrences(of: "-[", with: "").replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: " ", with: ".")
        let path = ((dir as NSString).deletingLastPathComponent as NSString).appendingPathComponent("tsan-\(clean).txt")
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// Gate: any report in the window fails the test ("TSan reports: ..."; the expected-failure marker below
    /// matches only that text, so state failures and survey-state reports are never swallowed).
    @discardableResult
    func assertClean(test: XCTestCase, file: StaticString = #filePath, line: UInt = #line) -> Int {
        guard configured else {
            XCTFail("TSAN_OPTIONS has no log_path: run through `xt` (the tests read TSan reports from files)",
                    file: file, line: line)
            return 0
        }
        let text = newText()
        let count = TSanWindow.reportCount(in: text)
        if count > 0 {
            let summaries = text.split(separator: "\n").filter { $0.hasPrefix("SUMMARY:") }.map(String.init)
            let saved = save(text: text, test: test.name) ?? "not saved"
            print("TSAN-REPORTS \(test.name): \(count) report(s), saved \(saved)")
            summaries.forEach { print("TSAN-SUMMARY \(test.name): \($0)") }
            let surveyState = TSanWindow.surveyStateReports(in: text)
            if surveyState > 0 {  // never matched by expectTSanRace: a survey-state race stays a red test
                XCTFail("SURVEY STATE race (possible BS12 regression): \(surveyState) of \(count) in \(test.name) (\(saved))",
                        file: file, line: line)
            }
            XCTFail("TSan reports: \(count) in \(test.name) (\(saved)); \(summaries.joined(separator: " | "))",
                    file: file, line: line)
        }
        return count
    }

    /// Reports whose access stacks (top 3 frames of each side) touch survey state: activeSurveys, ActiveSurvey,
    /// Study.surveys, the notification uuid history, the question memory or SurveyLock itself.
    static func surveyStateReports(in text: String) -> Int {
        let markers = ["activeSurveys", "ActiveSurvey.", "Study.surveys", "surveyPushNotificationUUIDs",
                       "surveyQuestionMemory", "SurveyLock"]
        return text.components(separatedBy: "==================").filter { report in
            guard report.contains("WARNING: ThreadSanitizer") else { return false }
            let accessText = report.components(separatedBy: "Location is")[0].components(separatedBy: "Mutex M")[0]
            let topFrames = accessText.split(separator: "\n").filter { line in
                let trimmed = line.drop { $0 == " " }
                return ["#0 ", "#1 ", "#2 "].contains { trimmed.hasPrefix($0) }
            }
            return topFrames.contains { frame in markers.contains { frame.contains($0) } }
        }.count
    }
}

extension XCTestCase {
    /// Marks the TSan gate of this test as an expected failure (P6: a race outside survey state is filed as a
    /// bug, not fixed here). Only issues containing "TSan reports" are expected; the others stay real.
    /// Not strict: a race that does not show up in one run does not turn the test red.
    func expectTSanRace(_ id: String, _ oneLine: String) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        options.issueMatcher = { $0.compactDescription.contains("TSan reports") }  // XCTFail adds a "failed - " prefix
        XCTExpectFailure("\(id): \(oneLine)", options: options)
    }
}

// MARK: - Thread driver

final class Counter {
    private let lock = NSLock()
    private var value = 0
    func add(_ n: Int = 1) { lock.lock(); value += n; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

enum Stress {
    /// 3 s per test; XT_SOAK=1 (set by `XT_SOAK=1 xt`) makes it 30 s.
    static var seconds: TimeInterval {
        ProcessInfo.processInfo.environment["XT_SOAK"] == "1" ? 30 : 3
    }

    struct Worker {
        let name: String
        /// nil = the test thread (main); at most one main worker.
        let queue: DispatchQueue?
        /// Copies of the same body started on `queue` at once (use a concurrent global queue for n > 1).
        let copies: Int
        let pauseMicros: UInt32
        let body: () -> Void

        static func main(_ name: String, pause: UInt32 = 0, _ body: @escaping () -> Void) -> Worker {
            Worker(name: name, queue: nil, copies: 1, pauseMicros: pause, body: body)
        }
        static func on(_ queue: DispatchQueue, _ name: String, copies: Int = 1, pause: UInt32 = 0,
                       _ body: @escaping () -> Void) -> Worker {
            Worker(name: name, queue: queue, copies: copies, pauseMicros: pause, body: body)
        }
    }

    /// Runs every worker body in a loop until the deadline, all at the same time; returns iterations per worker.
    /// A hang (workers not done 30 s after the deadline) fails the test instead of blocking the run.
    @discardableResult
    static func run(_ test: XCTestCase, seconds: TimeInterval = Stress.seconds, _ workers: [Worker]) -> [String: Int] {
        let deadline = Date().addingTimeInterval(seconds)
        let group = DispatchGroup()
        let counters = Dictionary(uniqueKeysWithValues: workers.map { ($0.name, Counter()) })
        for worker in workers {
            guard let queue = worker.queue else { continue }
            for _ in 0..<worker.copies {
                group.enter()
                queue.async {
                    while Date() < deadline {
                        worker.body()
                        counters[worker.name]!.add()
                        if worker.pauseMicros > 0 { usleep(worker.pauseMicros) }
                    }
                    group.leave()
                }
            }
        }
        if let mainWorker = workers.first(where: { $0.queue == nil }) {
            while Date() < deadline {
                mainWorker.body()
                counters[mainWorker.name]!.add()
                if mainWorker.pauseMicros > 0 { usleep(mainWorker.pauseMicros) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.0005))  // let main-queue blocks run
            }
        } else {
            while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        if group.wait(timeout: .now() + 30) == .timedOut {
            XCTFail("stress workers did not finish 30 s after the deadline (hang)")
        }
        let result = counters.mapValues { $0.count }
        print("STRESS \(test.name): \(result.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        return result
    }
}

// MARK: - Study seeding

enum StressStudy {
    /// Never reachable: connection refused at once. A real server URL must never be used here.
    static let serverUrl = "http://127.0.0.1:9"
    /// Year 2100: no persistent timer action is due, so none of them starts a request.
    static let farFuture: Int64 = 4_102_444_800

    static func fixture(_ name: String) -> Any {
        let bundle = Bundle(for: TSanWindow.self)
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            fatalError("fixture \(name).json missing from the BeiweTests bundle")
        }
        return json
    }

    static func survey(_ key: String) -> [String: Any] {
        (fixture("surveys") as! [String: Any])[key] as! [String: Any]
    }

    static func surveyId(_ key: String) -> String { survey(key)["_id"] as! String }

    /// always available: basic, numeric; one-time (plain): one_time; trigger on first download: trigger.
    static let allKeys = ["basic", "numeric", "one_time", "trigger"]

    /// Study JSON in the shape of the UI test seeding (BeiweUITests/UITestSupport.launchSeeded).
    static func json(activeKeys: [String] = [], uploadDue: Bool) -> String {
        var active: [String: Any] = [:]
        for key in activeKeys {
            active[surveyId(key)] = ["survey": survey(key), "is_complete": false]
        }
        let study: [String: Any] = [
            "patientId": "p6stress",
            "participantConsented": true,
            "customApiUrl": serverUrl,
            "studySettings": fixture("study_settings"),
            "surveys": allKeys.map(survey),
            "active_surveys": active,
            "nextSurveyCheck": NSNumber(value: farFuture),
            "nextUploadCheck": NSNumber(value: uploadDue ? 0 : farFuture),
        ]
        return String(data: try! JSONSerialization.data(withJSONObject: study), encoding: .utf8)!
    }

    /// Fresh database with one study, loaded through the app's own `loadDefaultStudy` (so it has its database id).
    /// Stops the app timers through TimerManager's API and keeps every persistent check out of reach.
    @discardableResult
    static func seed(activeKeys: [String] = [], uploadDue: Bool = false) -> Study {
        let manager = StudyManager.sharedInstance
        manager.timerManager.stop_all_services()
        manager.timerManager.areServicesRunning = false
        Recline.shared.deleteDatabaseForUITests()
        Recline.shared.open()
        let study = Mapper<Study>().map(JSONString: json(activeKeys: activeKeys, uploadDue: uploadDue))!
        Recline.shared.save(study)
        manager.loadDefaultStudy()
        let loaded = manager.currentStudy!
        loaded.nextDeviceSettingsCheck = farFuture  // not persisted, so loading leaves it nil (= due)
        manager.setApiCredentials()  // ApiManager points at serverUrl, not at anything real
        DataStorageManager.sharedInstance.ensureDirectoriesExist()  // upload() enumerates the upload directory
        return loaded
    }

    // MARK: snapshots and checks

    struct ActiveState: Equatable {
        let hasSurvey: Bool
        let surveyIdMatchesKey: Bool
        let isComplete: Bool
    }

    static func activeState(_ study: Study) -> [String: ActiveState] {
        SurveyLock.with {
            study.activeSurveys.reduce(into: [String: ActiveState]()) { result, entry in
                result[entry.key] = ActiveState(
                    hasSurvey: entry.value.survey != nil,
                    surveyIdMatchesKey: entry.value.survey?.surveyId == entry.key,
                    isComplete: entry.value.isComplete
                )
            }
        }
    }

    /// Invariants that hold after any interleaving once one single-threaded `updateActiveSurveys()` ran:
    /// every active survey is a real survey of the study and consistent, always-available and trigger surveys are
    /// present, nothing stays completed that should have been reset.
    static func assertConsistent(_ study: Study, file: StaticString = #filePath, line: UInt = #line) {
        StudyManager.sharedInstance.updateActiveSurveys()
        let state = activeState(study)
        let known = Set(allKeys.map(surveyId))
        for (id, entry) in state {
            XCTAssertTrue(known.contains(id), "phantom active survey \(id)", file: file, line: line)
            XCTAssertTrue(entry.hasSurvey, "active survey \(id) lost its survey", file: file, line: line)
            XCTAssertTrue(entry.surveyIdMatchesKey, "active survey \(id) holds another survey", file: file, line: line)
        }
        for key in ["basic", "numeric"] {  // always available: present and reset after completion
            XCTAssertEqual(state[surveyId(key)], ActiveState(hasSurvey: true, surveyIdMatchesKey: true, isComplete: false),
                           "\(key) (always available) wrong after update", file: file, line: line)
        }
        XCTAssertNotNil(state[surveyId("trigger")], "trigger survey missing", file: file, line: line)
    }

    /// Saves the study, reads it back from the database and compares the mapped JSON.
    static func assertSavedAndReadBackEqual(_ study: Study, file: StaticString = #filePath, line: UInt = #line) {
        Recline.shared.save(study)
        let studies: [Study] = Recline.shared.queryAll()
        guard let reread = studies.first else {
            return XCTFail("study not in the database after save", file: file, line: line)
        }
        let mine = Mapper<Study>().toJSON(study) as NSDictionary
        let theirs = Mapper<Study>().toJSON(reread) as NSDictionary
        if mine != theirs {
            let differing = Set(mine.allKeys.map { "\($0)" }).union(theirs.allKeys.map { "\($0)" })
                .filter { !(mine[$0] as AnyObject).isEqual(theirs[$0]) }.sorted()
            XCTFail("study differs after save and re-read in keys: \(differing)", file: file, line: line)
        }
    }

    // MARK: push payload (what a survey push carries)

    static var notificationDictJson: String {
        let dict = [surveyId("one_time"): ["p6-uuid-1", "p6-uuid-2"], surveyId("basic"): ["p6-uuid-3"]]
        return String(data: try! JSONSerialization.data(withJSONObject: dict), encoding: .utf8)!
    }
    /// receive time + three uuids
    static let entriesPerPush = 4
}
