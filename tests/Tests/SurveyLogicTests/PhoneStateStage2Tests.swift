import BeiweCore
import XCTest

/// Stage 2 of the phone-state report (schema_version 2): app history, debugger, badge, os / thermal, screen,
/// build profile, per-stream row info, placeholder-to-null. Stage-1 pins stay in PhoneStateLogicTests.
class PhoneStateStage2Tests: XCTestCase {
    private func section(_ report: [String: Any], _ key: String) -> [String: Any] {
        return report[key] as? [String: Any] ?? [:]
    }

    private func isNull(_ value: Any?) -> Bool {
        return value is NSNull
    }

    // MARK: schema

    func testSchemaVersionIsTwo() {
        AssertEqual(PhoneStateLogic.schemaVersion, 2)
        AssertEqual(PhoneStateLogic.buildReport(PhoneStateInputs())["schema_version"] as? Int, 2)
    }

    // MARK: placeholders

    func testNilIfPlaceholderMapsEveryAppPlaceholder() {
        // texts copied from Beiwe/Constants.swift (Ephemerals, DEFAULT_UNPOPULATED_APPINFO)
        for text in ["not populated, this is an app bug", "not populated", "(not populated yet?)", "never_populated",
                     "Not Populated", "  never_populated ", ""] {
            XCTAssertNil(PhoneStateLogic.nilIfPlaceholder(text), "\(text) is a placeholder")
        }
        XCTAssertNil(PhoneStateLogic.nilIfPlaceholder(nil))
    }

    func testNilIfPlaceholderKeepsRealValues() {
        for text in ["authorized", "denied", "available", "2026-12-08 13:15:31 America/New_York", "populated"] {
            AssertEqual(PhoneStateLogic.nilIfPlaceholder(text), text)
        }
    }

    // mPS2c finding 1: the first report showed the placeholder text for these two
    func testPermissionPlaceholdersBecomeNullInReport() {
        var i = PhoneStateInputs()
        i.notificationPermission = "not populated, this is an app bug"
        i.backgroundRefresh = "not populated, this is an app bug"
        let permission = section(PhoneStateLogic.buildReport(i), "permission")
        XCTAssertTrue(isNull(permission["notification"]))
        XCTAssertTrue(isNull(permission["background_refresh"]))
        i.notificationPermission = "authorized"
        i.backgroundRefresh = "available"
        let real = section(PhoneStateLogic.buildReport(i), "permission")
        AssertEqual(real["notification"] as? String, "authorized")
        AssertEqual(real["background_refresh"] as? String, "available")
    }

    // MARK: history time strings

    // format written by AppDelegate.currentTimestamp: "y-MM-dd HH:mm:ss" + " " + TimeZone.current.identifier
    func testParseHistoryTimeUtcAndZones() {
        AssertEqual(PhoneStateLogic.parseHistoryTimeMs("2026-12-08 13:15:31 UTC"), 1_796_735_731_000)
        // New York is UTC-5 in December: same wall clock, 5 h later in unix time
        AssertEqual(PhoneStateLogic.parseHistoryTimeMs("2026-12-08 13:15:31 America/New_York"), 1_796_753_731_000)
        // zone with no DST and a half-hour offset
        AssertEqual(PhoneStateLogic.parseHistoryTimeMs("2026-12-08 13:15:31 Asia/Kolkata"), 1_796_715_931_000)
    }

    func testParseHistoryTimeNullOnPlaceholderAndGarbage() {
        for text in [nil, "never_populated", "not populated", "", "garbage", "2026-12-08", "2026-12-08 13:15:31",
                     "2026-12-08 13:15:31 Not/AZone", "2026-13-45 99:99:99 UTC"] as [String?] {
            XCTAssertNil(PhoneStateLogic.parseHistoryTimeMs(text), "\(String(describing: text)) must not parse")
        }
    }

    func testHistoryFieldsInAppGroup() {
        var i = PhoneStateInputs()
        i.lastStartText = "2026-12-08 13:15:31 UTC"
        i.lastWillTerminateText = "never_populated"
        i.lastMemoryWarningText = "2026-12-08 13:16:00 UTC"
        i.lastSuccessfulLoginText = nil
        let app = section(PhoneStateLogic.buildReport(i), "app")
        AssertEqual(app["last_start_ms"] as? Int64, 1_796_735_731_000)
        XCTAssertTrue(isNull(app["last_will_terminate_ms"]))
        AssertEqual(app["last_memory_warning_ms"] as? Int64, 1_796_735_760_000)
        XCTAssertTrue(isNull(app["last_successful_login_ms"]))
    }

    // MARK: app / device / screen scalars

    func testDebuggerBadgeOsThermal() {
        var i = PhoneStateInputs()
        i.debuggerAttached = true
        i.iconBadge = 3
        i.osVersion = "16.7.2"
        i.thermalStateRaw = 2
        let report = PhoneStateLogic.buildReport(i)
        AssertEqual(section(report, "app")["debugger_attached"] as? Bool, true)
        AssertEqual(section(report, "app")["icon_badge"] as? Int, 3)
        AssertEqual(section(report, "device")["os_version"] as? String, "16.7.2")
        AssertEqual(section(report, "device")["thermal_state"] as? String, "serious")
    }

    func testThermalStateNames() {
        AssertEqual(PhoneStateLogic.thermalStateName(rawValue: 0), "nominal")
        AssertEqual(PhoneStateLogic.thermalStateName(rawValue: 1), "fair")
        AssertEqual(PhoneStateLogic.thermalStateName(rawValue: 2), "serious")
        AssertEqual(PhoneStateLogic.thermalStateName(rawValue: 3), "critical")
        XCTAssertNil(PhoneStateLogic.thermalStateName(rawValue: 4))
        XCTAssertNil(PhoneStateLogic.thermalStateName(rawValue: -1))
    }

    func testBrightnessOnlyInUnitRange() {
        AssertEqual(PhoneStateLogic.brightness(raw: 0.0), 0.0)
        AssertEqual(PhoneStateLogic.brightness(raw: 0.5), 0.5)
        AssertEqual(PhoneStateLogic.brightness(raw: 1.0), 1.0)
        XCTAssertNil(PhoneStateLogic.brightness(raw: -1))
        XCTAssertNil(PhoneStateLogic.brightness(raw: 1.5))
        XCTAssertNil(PhoneStateLogic.brightness(raw: .nan))
    }

    // rule: the screen is on if the app is in front; every other state cannot tell (lock screen can be lit), never false
    func testScreenOnInferredRule() {
        AssertEqual(PhoneStateLogic.screenOnInferred(appState: "foreground"), true)
        for state in ["background", "inactive", "unknown", ""] {
            XCTAssertNil(PhoneStateLogic.screenOnInferred(appState: state), state)
        }
    }

    func testScreenGroup() {
        var i = PhoneStateInputs()
        i.appState = "foreground"
        i.screenBrightnessRaw = 0.25
        var screen = section(PhoneStateLogic.buildReport(i), "screen")
        AssertEqual(screen["brightness"] as? Double, 0.25)
        AssertEqual(screen["on_inferred"] as? Bool, true)
        i.appState = "background"
        i.screenBrightnessRaw = -1
        screen = section(PhoneStateLogic.buildReport(i), "screen")
        XCTAssertTrue(isNull(screen["brightness"]))
        XCTAssertTrue(isNull(screen["on_inferred"]))
        let empty = section(PhoneStateLogic.buildReport(PhoneStateInputs()), "screen")
        XCTAssertTrue(isNull(empty["brightness"]))
        XCTAssertTrue(isNull(empty["on_inferred"]))
    }

    // MARK: build profile

    func testBuildProfileSummaryCountsAndNamesOnly() {
        let created = Date(timeIntervalSince1970: 1_796_000_000)
        let expires = Date(timeIntervalSince1970: 1_796_604_800)
        let plist: [String: Any] = [
            "CreationDate": created,
            "ExpirationDate": expires,
            "ProvisionedDevices": ["UDID-AAA", "UDID-BBB", "UDID-CCC"],
            "Entitlements": ["get-task-allow": true, "aps-environment": "development",
                             "com.apple.developer.team-identifier": "TEAMSECRET"],
            "TeamIdentifier": ["TEAMSECRET"],
        ]
        let summary = PhoneStateLogic.buildProfileSummary(plist: plist)
        AssertEqual(summary.creationMs, 1_796_000_000_000)
        AssertEqual(summary.expirationMs, 1_796_604_800_000)
        AssertEqual(summary.provisionedDeviceCount, 3)
        AssertEqual(summary.entitlementKeys, ["aps-environment", "com.apple.developer.team-identifier", "get-task-allow"])
    }

    func testBuildProfileSummaryMissingPartsAreNull() {
        let summary = PhoneStateLogic.buildProfileSummary(plist: ["Entitlements": [String: Any]()])
        XCTAssertNil(summary.creationMs)
        XCTAssertNil(summary.expirationMs)
        XCTAssertNil(summary.provisionedDeviceCount)  // store / enterprise profiles have no device list
        AssertEqual(summary.entitlementKeys, [])
        let none = PhoneStateLogic.buildProfileSummary(plist: [:])
        XCTAssertNil(none.entitlementKeys)
    }

    func testBuildGroupNeverHoldsDeviceIdsOrEntitlementValues() throws {
        var i = PhoneStateInputs()
        let summary = PhoneStateLogic.buildProfileSummary(plist: [
            "ProvisionedDevices": ["00008030-001234567890802E"],
            "Entitlements": ["aps-environment": "development", "application-identifier": "TEAMSECRET.org.x"],
        ])
        i.buildExpirationMs = summary.expirationMs
        i.buildCreationMs = summary.creationMs
        i.buildProvisionedDeviceCount = summary.provisionedDeviceCount
        i.buildEntitlementKeys = summary.entitlementKeys
        let report = PhoneStateLogic.buildReport(i)
        let build = section(report, "build")
        AssertEqual(build["provisioned_device_count"] as? Int, 1)
        AssertEqual(build["entitlement_keys"] as? [String], ["application-identifier", "aps-environment"])
        let text = String(decoding: try PhoneStateLogic.serialize(report), as: UTF8.self)
        XCTAssertFalse(text.contains("00008030"))
        XCTAssertFalse(text.contains("TEAMSECRET"))
        XCTAssertFalse(text.contains("development"))
    }

    // the profile file is a CMS blob: binary around one XML plist
    func testExtractPlistSliceFromCmsBlob() throws {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>Name</key><string>x</string></dict></plist>"
        var blob = Data([0x30, 0x82, 0x01, 0xFF, 0x00, 0x80])
        blob.append(xml.data(using: .utf8)!)
        blob.append(Data([0x00, 0xA0, 0xFF, 0xFE]))
        let slice = try XCTUnwrap(PhoneStateLogic.extractPlistSlice(from: blob))
        let parsed = try PropertyListSerialization.propertyList(from: slice, options: [], format: nil) as? [String: Any]
        AssertEqual(parsed?["Name"] as? String, "x")
        XCTAssertNil(PhoneStateLogic.extractPlistSlice(from: Data([0x01, 0x02, 0x03])))
        XCTAssertNil(PhoneStateLogic.extractPlistSlice(from: Data()))
    }

    func testBuildGroupNullWhenNoProfile() {
        let build = section(PhoneStateLogic.buildReport(PhoneStateInputs()), "build")
        for key in ["expiration_ms", "creation_ms", "provisioned_device_count", "entitlement_keys"] {
            XCTAssertTrue(isNull(build[key]), key)
        }
    }

    // MARK: stream names and rows

    func testStreamNameFromFileName() {
        AssertEqual(PhoneStateLogic.streamName(fromFileName: "abc12345_gps_1796753731005.csv"), "gps")
        AssertEqual(PhoneStateLogic.streamName(fromFileName: "abc12345_powerState_1796753731005.csv"), "powerState")
        // writer names files "<user>_<type>_<ms>": a type may hold "_" (ios_log)
        AssertEqual(PhoneStateLogic.streamName(fromFileName: "abc12345_ios_log_1796753731005.csv"), "ios_log")
        for bad in ["state.json", "abc12345_gps.csv", "abc12345_gps_notms.csv", "abc12345__1796753731005.csv",
                    "_gps_1796753731005.csv", "abc12345_gps_1796753731005.mp4", ""] {
            XCTAssertNil(PhoneStateLogic.streamName(fromFileName: bad), bad)
        }
    }

    // line 1 = RSA key line, line 2 = encrypted csv header, then one line per row
    func testRowCountSubtractsKeyAndHeaderLines() {
        AssertEqual(PhoneStateLogic.rowCount(newlineCount: 0), 0)
        AssertEqual(PhoneStateLogic.rowCount(newlineCount: 1), 0)
        AssertEqual(PhoneStateLogic.rowCount(newlineCount: 2), 0)
        AssertEqual(PhoneStateLogic.rowCount(newlineCount: 3), 1)
        AssertEqual(PhoneStateLogic.rowCount(newlineCount: 1002), 1000)
    }

    func testShouldScanHonorsCap() {
        XCTAssertTrue(PhoneStateLogic.shouldScan(sizeBytes: 0))
        XCTAssertTrue(PhoneStateLogic.shouldScan(sizeBytes: PhoneStateLogic.streamScanCapBytes))
        XCTAssertFalse(PhoneStateLogic.shouldScan(sizeBytes: PhoneStateLogic.streamScanCapBytes + 1))
    }

    func testAggregateSumsFilesOfOneStream() throws {
        let streams = PhoneStateLogic.aggregate(files: [
            PhoneStateStreamFile(name: "u_gps_1.csv", rowCount: 10, lastMs: 5_000),
            PhoneStateStreamFile(name: "u_gps_2.csv", rowCount: 5, lastMs: 9_000),
            PhoneStateStreamFile(name: "u_ios_log_3.csv", rowCount: 2, lastMs: 7_000),
            PhoneStateStreamFile(name: "state.json", rowCount: 1, lastMs: 1),
        ])
        AssertEqual(Set(streams.keys), ["gps", "ios_log"])
        let gps = try XCTUnwrap(streams["gps"])
        AssertEqual(gps["row_count"] as? Int, 15)
        AssertEqual(gps["row_count_capped"] as? Bool, false)
        AssertEqual(gps["last_row_ms"] as? Int64, 9_000)
        AssertEqual(gps["file_count"] as? Int, 2)
        AssertEqual(streams["ios_log"]?["row_count"] as? Int, 2)
    }

    // a file that was not scanned (over the cap) makes the stream count null + capped, time still known
    func testAggregateCappedFileGivesNullCount() throws {
        let streams = PhoneStateLogic.aggregate(files: [
            PhoneStateStreamFile(name: "u_accel_1.csv", rowCount: 10, lastMs: 5_000),
            PhoneStateStreamFile(name: "u_accel_2.csv", rowCount: nil, lastMs: 8_000),
        ])
        let accel = try XCTUnwrap(streams["accel"])
        XCTAssertTrue(isNull(accel["row_count"]))
        AssertEqual(accel["row_count_capped"] as? Bool, true)
        AssertEqual(accel["last_row_ms"] as? Int64, 8_000)
    }

    func testAggregateEmpty() {
        AssertEqual(PhoneStateLogic.aggregate(files: []).count, 0)
    }

    func testStreamsInReport() throws {
        var i = PhoneStateInputs()
        i.streams = PhoneStateLogic.aggregate(files: [PhoneStateStreamFile(name: "u_gps_1.csv", rowCount: 4, lastMs: 1_000)])
        let streams = section(PhoneStateLogic.buildReport(i), "streams")
        AssertEqual(streams["gps"] as? [String: Any] != nil, true)
        XCTAssertTrue(isNull(PhoneStateLogic.buildReport(PhoneStateInputs())["streams"]))
        let text = String(decoding: try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(i)), as: UTF8.self)
        XCTAssertTrue(text.contains("\"row_count\""))
    }

    // MARK: stage-1 keys stay

    func testStage1KeysStillThere() {
        let report = PhoneStateLogic.buildReport(PhoneStateInputs())
        for key in ["schema_version", "report_time_ms", "reason", "app", "network", "permission", "power", "device", "ui",
                    "sensors", "files", "study", "push"] {
            XCTAssertNotNil(report[key], key)
        }
        for key in ["state", "last_became_active_ms", "last_entered_background_ms", "idle_timer_disabled",
                    "keep_screen_on_env", "animations_enabled", "launch_env_keys"] {
            XCTAssertNotNil(section(report, "app")[key], key)
        }
        for key in ["protected_data_available", "locked_inferred"] {
            XCTAssertNotNil(section(report, "device")[key], key)
        }
    }
}
