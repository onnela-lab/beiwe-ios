import XCTest

/// The connected-network Wi-Fi stream (wifiLog) wiring, mBD11e. Simulator only (the runner reads the app's container).
/// NEHotspotNetwork.fetchCurrent returns nil on the simulator, so these pin when the service starts, not the rows.

/// Event names in the app log (ios_log, column 5) of every ios_log file created since `sinceMs`, both folders.
private func logEvents(sinceMs: Int64) -> [String] {
    var events: [String] = []
    for folder in [AppFiles.Folder.upload, .current] {
        for name in AppFiles.streamFiles(folder, stream: "ios_log", sinceMs: sinceMs) {
            for line in AppFiles.decryptedLines(folder, name) ?? [] {
                let columns = line.components(separatedBy: ",")
                if columns.count > 4 { events.append(columns[4]) }
            }
        }
    }
    return events
}

/// Polls the app log until `event` shows up; true if it did within `timeout` seconds.
private func waitForEvent(_ event: String, sinceMs: Int64, timeout: TimeInterval) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    repeat {
        if logEvents(sinceMs: sinceMs).contains(event) { return true }
        usleep(500_000)
    } while Date() < end
    return false
}

private func wifiFiles(sinceMs: Int64) -> [String] {
    [AppFiles.Folder.upload, .current].flatMap { AppFiles.streamFiles($0, stream: "wifiLog", sinceMs: sinceMs) }
}

final class WifiFileUITests: SeededSurveyTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("the app's data files are readable only on the simulator")
        #endif
    }

    // wifi on and the key received from the server: the service starts with the other always-on services
    func testWifiServiceStartsWhenSettingAndHashingKeyArePresent() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["basic"], deviceSettings: ["wifi": true, "use_anonymized_hashing": true])
        AssertTrue(waitForEvent("wifi_on", sinceMs: start, timeout: 15),
                   "no wifi_on in the app log; events: \(logEvents(sinceMs: start)); screen:\n\(app.debugDescription)")
    }

    // a study stored before this app version has no use_anonymized_hashing: the feature stays off until a pull brings it
    func testWifiStaysOffWhenHashingKeyIsMissing() {
        let start = AppFiles.nowMs()
        // reachability on is the control: it starts in the same tick as wifi would
        launchSeeded(surveys: ["basic"], deviceSettings: ["wifi": true, "reachability": true])
        AssertTrue(waitForEvent("reachability_on", sinceMs: start, timeout: 15), "control stream did not start: \(logEvents(sinceMs: start))")
        sleep(3)
        AssertFalse(logEvents(sinceMs: start).contains("wifi_on"), "wifi started without the hashing key: \(logEvents(sinceMs: start))")
        AssertEqual(wifiFiles(sinceMs: start), [], "wifiLog file without the hashing key")
    }

    // wifi off in the study: no service even though the key is there
    func testWifiStaysOffWhenSettingIsOff() {
        let start = AppFiles.nowMs()
        launchSeeded(surveys: ["basic"], deviceSettings: ["wifi": false, "reachability": true, "use_anonymized_hashing": true])
        AssertTrue(waitForEvent("reachability_on", sinceMs: start, timeout: 15), "control stream did not start: \(logEvents(sinceMs: start))")
        sleep(3)
        AssertFalse(logEvents(sinceMs: start).contains("wifi_on"), "wifi started with the setting off: \(logEvents(sinceMs: start))")
        AssertEqual(wifiFiles(sinceMs: start), [], "wifiLog file with the setting off")
    }
}
