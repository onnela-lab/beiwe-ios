import BeiweCore
import XCTest

class PhoneStateLogicTests: XCTestCase {
    // MARK: helpers

    private func section(_ report: [String: Any], _ key: String) -> [String: Any] {
        return report[key] as? [String: Any] ?? [:]
    }

    private func isNull(_ value: Any?) -> Bool {
        return value is NSNull
    }

    private func fullInputs() -> PhoneStateInputs {
        var i = PhoneStateInputs()
        i.reason = "timer"
        i.nowMs = 1_700_000_000_123
        i.appState = "foreground"
        i.lastBecameActiveMs = 1_700_000_000_000
        i.lastEnteredBackgroundMs = 1_699_999_000_000
        i.idleTimerDisabled = true
        i.keepScreenOnEnv = "1"
        i.animationsEnabled = false
        i.launchEnvKeys = ["BEIWE_UITEST_NO_ANIMATIONS", "BEIWE_KEEP_SCREEN_ON"]
        i.networkIsSatisfied = true
        i.networkStatusRaw = "satisfied"
        i.networkExpensive = false
        i.networkInterfaces = ["wifi"]
        i.locationPermission = "always"
        i.locationAccuracy = "full"
        i.notificationPermission = "authorized"
        i.microphonePermission = "granted"
        i.backgroundRefresh = "available"
        i.batteryLevelRaw = 0.55
        i.batteryState = "charging"
        i.lowPowerMode = false
        i.protectedDataAvailable = true
        i.topScreen = "MainViewController"
        i.sensorsAvailable = ["accelerometer": true, "gyroscope": true, "magnetometer": false, "device_motion": true]
        i.currentDataFiles = [PhoneStateFile(name: "a.csv", sizeBytes: 10, ageSeconds: 5)]
        i.uploadDataFiles = []
        i.devStateFiles = [PhoneStateFile(name: "state.json", sizeBytes: 900, ageSeconds: 1)]
        i.studyLoaded = true
        i.currentDataCount = 1
        i.uploadDataCount = 0
        i.lastForegroundPushMs = 1_700_000_000_500
        i.lastBackgroundPushMs = nil
        return i
    }

    // MARK: enable condition

    // on unless the env value is exactly "0"; only a -Onone build ever
    func testIsEnabledTruthTable() {
        AssertTrue(PhoneStateLogic.isEnabled(debugAssert: true, envValue: nil))
        AssertTrue(PhoneStateLogic.isEnabled(debugAssert: true, envValue: "1"))
        AssertTrue(PhoneStateLogic.isEnabled(debugAssert: true, envValue: ""))
        AssertFalse(PhoneStateLogic.isEnabled(debugAssert: true, envValue: "0"))
        AssertFalse(PhoneStateLogic.isEnabled(debugAssert: false, envValue: nil))
        AssertFalse(PhoneStateLogic.isEnabled(debugAssert: false, envValue: "1"))
        AssertFalse(PhoneStateLogic.isEnabled(debugAssert: false, envValue: "0"))
    }

    // bumped 1 -> 2 for the stage-2 keys (new keys only; stage-1 keys pinned below and in PhoneStateStage2Tests)
    func testSchemaVersionIsTwo() {
        AssertEqual(PhoneStateLogic.schemaVersion, 2)
    }

    // MARK: app state name

    func testAppStateNameFromUIApplicationRawValues() {
        AssertEqual(PhoneStateLogic.appStateName(rawValue: 0), "foreground")
        AssertEqual(PhoneStateLogic.appStateName(rawValue: 1), "inactive")
        AssertEqual(PhoneStateLogic.appStateName(rawValue: 2), "background")
        AssertEqual(PhoneStateLogic.appStateName(rawValue: 7), "unknown")
        AssertEqual(PhoneStateLogic.appStateName(rawValue: -1), "unknown")
    }

    // MARK: battery (PS31 trap)

    // monitoring off: UIDevice.batteryLevel is -1, must not read as a level
    func testBatteryLevelMinusOneIsNull() {
        XCTAssertNil(PhoneStateLogic.batteryLevel(raw: -1))
        XCTAssertNil(PhoneStateLogic.batteryLevel(raw: -0.5))
        XCTAssertNil(PhoneStateLogic.batteryLevel(raw: Double.nan))
    }

    func testBatteryLevelKeepsRealValues() {
        AssertEqual(PhoneStateLogic.batteryLevel(raw: 0), 0.0)
        AssertEqual(PhoneStateLogic.batteryLevel(raw: 0.55), 0.55)
        AssertEqual(PhoneStateLogic.batteryLevel(raw: 1), 1.0)
    }

    func testReportBatteryMinusOneBecomesNull() {
        var i = fullInputs()
        i.batteryLevelRaw = -1
        let power = section(PhoneStateLogic.buildReport(i), "power")
        XCTAssertTrue(isNull(power["battery_level"]), "key present, value null")
        AssertEqual(power["battery_state"] as? String, "charging")
    }

    // MARK: network (BD11 trap)

    func testPathClassPriorityAndNone() {
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: []), "none")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["wifi"]), "wifi")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["cellular"]), "cellular")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["cellular", "wifi"]), "wifi")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["cellular", "wired"]), "wired")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["loopback"]), "loopback")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["other"]), "other")
        AssertEqual(PhoneStateLogic.pathClass(interfaceTypes: ["bogus"]), "other")
    }

    // airplane: no network and no interface at all; a Wi-Fi that is up but offline is not airplane
    func testInferAirplane() {
        AssertTrue(PhoneStateLogic.inferAirplane(isSatisfied: false, interfaceTypes: []))
        AssertFalse(PhoneStateLogic.inferAirplane(isSatisfied: false, interfaceTypes: ["wifi"]))
        AssertFalse(PhoneStateLogic.inferAirplane(isSatisfied: true, interfaceTypes: []))
        AssertFalse(PhoneStateLogic.inferAirplane(isSatisfied: true, interfaceTypes: ["cellular"]))
    }

    // BD11: wifi interface up but no network must show path_class wifi AND reachable false, never wifi alone
    func testPathClassAndReachableAreSeparateFields() {
        var i = fullInputs()
        i.networkIsSatisfied = false
        i.networkStatusRaw = "unsatisfied"
        i.networkExpensive = false
        i.networkInterfaces = ["wifi"]
        let net = section(PhoneStateLogic.buildReport(i), "network")
        AssertEqual(net["path_class"] as? String, "wifi")
        AssertEqual(net["reachable"] as? Bool, false)
        AssertEqual(net["status_raw"] as? String, "unsatisfied")
        AssertEqual(net["airplane_inferred"] as? Bool, false)
        AssertEqual(net["expensive"] as? Bool, false)
        AssertEqual(net["interfaces"] as? [String], ["wifi"])
    }

    func testNetworkAirplaneCase() {
        var i = fullInputs()
        i.networkIsSatisfied = false
        i.networkStatusRaw = "unsatisfied"
        i.networkInterfaces = []
        let net = section(PhoneStateLogic.buildReport(i), "network")
        AssertEqual(net["path_class"] as? String, "none")
        AssertEqual(net["reachable"] as? Bool, false)
        AssertEqual(net["airplane_inferred"] as? Bool, true)
    }

    // before the first NWPath update nothing is known: null, never a guessed "none"
    func testNetworkUnknownBeforeFirstPathUpdate() {
        var i = fullInputs()
        i.networkIsSatisfied = nil
        i.networkStatusRaw = nil
        i.networkExpensive = nil
        i.networkInterfaces = nil
        let net = section(PhoneStateLogic.buildReport(i), "network")
        for key in ["path_class", "reachable", "status_raw", "airplane_inferred", "expensive", "interfaces"] {
            XCTAssertTrue(isNull(net[key]), "\(key) must be null")
        }
    }

    // MARK: lock state (PS7 trap)

    func testLockedInferredNeedsAppState() {
        AssertEqual(PhoneStateLogic.lockedInferred(protectedDataAvailable: false, appState: "background"), true)
        AssertEqual(PhoneStateLogic.lockedInferred(protectedDataAvailable: false, appState: "inactive"), true)
        // no passcode: data is always available, so "available" in the background proves nothing
        XCTAssertNil(PhoneStateLogic.lockedInferred(protectedDataAvailable: true, appState: "background"))
        XCTAssertNil(PhoneStateLogic.lockedInferred(protectedDataAvailable: true, appState: "inactive"))
        // in front means the screen is unlocked, whatever the protected-data flag says
        AssertEqual(PhoneStateLogic.lockedInferred(protectedDataAvailable: true, appState: "foreground"), false)
        AssertEqual(PhoneStateLogic.lockedInferred(protectedDataAvailable: false, appState: "foreground"), false)
        XCTAssertNil(PhoneStateLogic.lockedInferred(protectedDataAvailable: true, appState: "unknown"))
        XCTAssertNil(PhoneStateLogic.lockedInferred(protectedDataAvailable: false, appState: "unknown"))
    }

    func testReportDeviceLockedUsesAppState() {
        var i = fullInputs()
        i.appState = "background"
        i.protectedDataAvailable = true
        var device = section(PhoneStateLogic.buildReport(i), "device")
        XCTAssertTrue(isNull(device["locked_inferred"]))
        AssertEqual(device["protected_data_available"] as? Bool, true)
        i.protectedDataAvailable = false
        device = section(PhoneStateLogic.buildReport(i), "device")
        AssertEqual(device["locked_inferred"] as? Bool, true)
    }

    func testReportLockedNullWhenInputsMissing() {
        var i = fullInputs()
        i.protectedDataAvailable = nil
        var device = section(PhoneStateLogic.buildReport(i), "device")
        XCTAssertTrue(isNull(device["locked_inferred"]))
        XCTAssertTrue(isNull(device["protected_data_available"]))
        i = fullInputs()
        i.appState = nil
        device = section(PhoneStateLogic.buildReport(i), "device")
        XCTAssertTrue(isNull(device["locked_inferred"]))
    }

    // MARK: report shape

    func testReportHeaderAndGroups() {
        let report = PhoneStateLogic.buildReport(fullInputs())
        AssertEqual(report["schema_version"] as? Int, 2)
        AssertEqual(report["report_time_ms"] as? Int64, 1_700_000_000_123)
        AssertEqual(report["reason"] as? String, "timer")
        AssertEqual(Set(report.keys), ["schema_version", "report_time_ms", "reason", "app", "network", "permission",
                                       "power", "device", "ui", "sensors", "files", "study", "push",
                                       "screen", "build", "streams"])
    }

    func testReportAppGroup() {
        let app = section(PhoneStateLogic.buildReport(fullInputs()), "app")
        AssertEqual(app["state"] as? String, "foreground")
        AssertEqual(app["last_became_active_ms"] as? Int64, 1_700_000_000_000)
        AssertEqual(app["last_entered_background_ms"] as? Int64, 1_699_999_000_000)
        AssertEqual(app["idle_timer_disabled"] as? Bool, true)
        AssertEqual(app["keep_screen_on_env"] as? String, "1")
        AssertEqual(app["animations_enabled"] as? Bool, false)
        // keys are sorted so the file diffs cleanly
        AssertEqual(app["launch_env_keys"] as? [String], ["BEIWE_KEEP_SCREEN_ON", "BEIWE_UITEST_NO_ANIMATIONS"])
    }

    func testReportPermissionPowerUiSensorsPush() {
        let report = PhoneStateLogic.buildReport(fullInputs())
        let perm = section(report, "permission")
        AssertEqual(perm["location"] as? String, "always")
        AssertEqual(perm["location_accuracy"] as? String, "full")
        AssertEqual(perm["notification"] as? String, "authorized")
        AssertEqual(perm["microphone"] as? String, "granted")
        AssertEqual(perm["background_refresh"] as? String, "available")
        let power = section(report, "power")
        AssertEqual(power["battery_level"] as? Double, 0.55)
        AssertEqual(power["low_power_mode"] as? Bool, false)
        AssertEqual(section(report, "ui")["top_screen"] as? String, "MainViewController")
        let avail = section(report, "sensors")["available"] as? [String: Bool]
        AssertEqual(avail?["magnetometer"], false)
        AssertEqual(avail?["device_motion"], true)
        let push = section(report, "push")
        AssertEqual(push["last_foreground_ms"] as? Int64, 1_700_000_000_500)
        XCTAssertTrue(isNull(push["last_background_ms"]))
    }

    func testReportFilesAndStudy() {
        let report = PhoneStateLogic.buildReport(fullInputs())
        let files = section(report, "files")
        let current = files["currentdata"] as? [[String: Any]]
        AssertEqual(current?.count, 1)
        AssertEqual(current?.first?["name"] as? String, "a.csv")
        AssertEqual(current?.first?["size_bytes"] as? Int64, 10)
        AssertEqual(current?.first?["age_s"] as? Int, 5)
        AssertEqual((files["uploaddata"] as? [[String: Any]])?.count, 0)
        AssertEqual((files["dev_state"] as? [[String: Any]])?.first?["name"] as? String, "state.json")
        let study = section(report, "study")
        AssertEqual(study["loaded"] as? Bool, true)
        let counts = study["file_counts"] as? [String: Int]
        AssertEqual(counts?["currentdata"], 1)
        AssertEqual(counts?["uploaddata"], 0)
    }

    // a fresh inputs value (nothing read yet) still builds every group, with nulls
    func testEmptyInputsBuildAllGroupsWithNulls() {
        let report = PhoneStateLogic.buildReport(PhoneStateInputs())
        XCTAssertTrue(isNull(section(report, "app")["state"]))
        XCTAssertTrue(isNull(section(report, "permission")["location"]))
        XCTAssertTrue(isNull(section(report, "power")["battery_level"]))
        XCTAssertTrue(isNull(section(report, "study")["loaded"]))
        AssertEqual(report["schema_version"] as? Int, 2)
    }

    // MARK: privacy

    // keys only: a launch env value could hold anything, and no SSID / device id / secret key exists in the report
    func testReportHasNoForbiddenKeysOrEnvValues() throws {
        var i = fullInputs()
        i.launchEnvKeys = ["BEIWE_STATE_REPORT"]
        let text = String(decoding: try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(i)), as: UTF8.self)
        for forbidden in ["ssid", "SSID", "wifi_name", "device_id", "identifierForVendor", "password", "secret",
                          "public_key", "patient_id"] {
            XCTAssertFalse(text.contains(forbidden), "report must not hold \(forbidden)")
        }
    }

    // MARK: serialize

    func testSerializeSortedKeysAndNulls() throws {
        let data = try PhoneStateLogic.serialize(["b": 1, "a": NSNull(), "c": ["z": true, "y": 2]])
        let text = String(decoding: data, as: UTF8.self)
        let compact = text.filter { !$0.isWhitespace }
        AssertEqual(compact, "{\"a\":null,\"b\":1,\"c\":{\"y\":2,\"z\":true}}")
    }

    // times stay integers (ms), no ISO text, no float notation
    func testSerializeKeepsMillisecondsAsIntegers() throws {
        let data = try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(fullInputs()))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"report_time_ms\" : 1700000000123"))
        XCTAssertFalse(text.contains("e+"))
        XCTAssertFalse(text.contains("T22:13"))
        let back = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        AssertEqual((back?["network"] as? [String: Any])?["reachable"] as? Bool, true)
    }

    func testSerializedReportIsDeterministic() throws {
        let a = try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(fullInputs()))
        let b = try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(fullInputs()))
        AssertEqual(a, b)
    }
}
