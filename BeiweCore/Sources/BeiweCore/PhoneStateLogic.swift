import Foundation

/// One file in a listed directory.
public struct PhoneStateFile {
    public var name: String
    public var sizeBytes: Int64
    public var ageSeconds: Int

    public init(name: String, sizeBytes: Int64, ageSeconds: Int) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.ageSeconds = ageSeconds
    }
}

/// One data file as the stream scan saw it. rowCount nil = not counted (over the size cap or unreadable).
public struct PhoneStateStreamFile {
    public var name: String
    public var rowCount: Int?
    public var lastMs: Int64

    public init(name: String, rowCount: Int?, lastMs: Int64) {
        self.name = name
        self.rowCount = rowCount
        self.lastMs = lastMs
    }
}

/// What the signed provisioning profile says about this build; counts and names only, never ids or values.
public struct PhoneStateProfileSummary {
    public var creationMs: Int64?
    public var expirationMs: Int64?
    public var provisionedDeviceCount: Int?
    public var entitlementKeys: [String]?
}

/// Everything the collector read, as plain values. nil = not read / not known: the report shows JSON null.
/// Enums (permissions, battery state) arrive as strings so no UIKit / CoreLocation type is needed here.
public struct PhoneStateInputs {
    // header
    public var reason: String?
    public var nowMs: Int64?
    // app
    public var appState: String?  // "foreground", "inactive", "background", "unknown"
    public var lastBecameActiveMs: Int64?
    public var lastEnteredBackgroundMs: Int64?
    public var idleTimerDisabled: Bool?
    public var keepScreenOnEnv: String?
    public var animationsEnabled: Bool?
    public var launchEnvKeys: [String]?
    // network, from the latest NWPath; interface types: wifi, cellular, wired, loopback, other
    public var networkIsSatisfied: Bool?
    public var networkStatusRaw: String?
    public var networkExpensive: Bool?
    public var networkInterfaces: [String]?
    // permission
    public var locationPermission: String?
    public var locationAccuracy: String?
    public var notificationPermission: String?
    public var microphonePermission: String?
    public var backgroundRefresh: String?
    // power
    public var batteryLevelRaw: Double?
    public var batteryState: String?
    public var lowPowerMode: Bool?
    // device
    public var protectedDataAvailable: Bool?
    // ui
    public var topScreen: String?
    // sensors
    public var sensorsAvailable: [String: Bool]?
    // files, study
    public var currentDataFiles: [PhoneStateFile]?
    public var uploadDataFiles: [PhoneStateFile]?
    public var devStateFiles: [PhoneStateFile]?
    public var studyLoaded: Bool?
    public var currentDataCount: Int?
    public var uploadDataCount: Int?
    // push
    public var lastForegroundPushMs: Int64?
    public var lastBackgroundPushMs: Int64?
    // stage 2: app history, raw "y-MM-dd HH:mm:ss <zone id>" strings or the app's placeholder text
    public var lastStartText: String?
    public var lastWillTerminateText: String?
    public var lastMemoryWarningText: String?
    public var lastSuccessfulLoginText: String?
    public var debuggerAttached: Bool?
    public var iconBadge: Int?
    // device / screen; thermal state arrives as ProcessInfo.ThermalState.rawValue
    public var osVersion: String?
    public var thermalStateRaw: Int?
    public var screenBrightnessRaw: Double?
    // build profile (see buildProfileSummary)
    public var buildExpirationMs: Int64?
    public var buildCreationMs: Int64?
    public var buildProvisionedDeviceCount: Int?
    public var buildEntitlementKeys: [String]?
    // per-stream row info (see aggregate)
    public var streams: [String: [String: Any]]?

    public init() {}
}

/// Pure logic of the dev-only phone-state report (JSON file in the app container, debug builds only).
/// Keys are platform-neutral snake_case; times are unix ms ints; no Wi-Fi name, device id or study secret.
public enum PhoneStateLogic {
    public static let schemaVersion = 2

    /// Debug-assert (-Onone) builds only; on unless env is exactly "0" (a report changes no app behavior).
    public static func isEnabled(debugAssert: Bool, envValue: String?) -> Bool {
        return debugAssert && envValue != "0"
    }

    /// UIApplication.State raw values: active 0, inactive 1, background 2.
    public static func appStateName(rawValue: Int) -> String {
        switch rawValue {
        case 0: return "foreground"
        case 1: return "inactive"
        case 2: return "background"
        default: return "unknown"
        }
    }

    /// UIDevice.batteryLevel is -1 while battery monitoring is off: that is "unknown", never a level.
    public static func batteryLevel(raw: Double) -> Double? {
        guard raw.isFinite, raw >= 0 else {
            return nil
        }
        return raw
    }

    /// Class of the interfaces on the path, independent of whether the path is usable (BD11: the old row said
    /// wifi with no network); "reachable" is its own field. Unknown names count as "other".
    public static func pathClass(interfaceTypes: [String]) -> String {
        if interfaceTypes.isEmpty {
            return "none"
        }
        for known in ["wifi", "wired", "cellular", "other", "loopback"] where interfaceTypes.contains(known) {
            return known
        }
        return "other"
    }

    /// iOS has no airplane-mode flag: no usable network and no interface at all is the best guess.
    /// Wi-Fi joined but offline has an interface, so it is not airplane.
    public static func inferAirplane(isSatisfied: Bool, interfaceTypes: [String]) -> Bool {
        return !isSatisfied && interfaceTypes.isEmpty
    }

    /// Protected data is always available on a phone without passcode, so "available" proves nothing while the app
    /// is not in front; only "unavailable" does. In front means unlocked. nil = cannot tell.
    public static func lockedInferred(protectedDataAvailable: Bool, appState: String) -> Bool? {
        if appState == "foreground" {
            return false
        }
        guard appState == "background" || appState == "inactive" else {
            return nil
        }
        return protectedDataAvailable ? nil : true
    }

    // MARK: stage 2

    /// Texts the app stores before a value exists (Beiwe/Constants.swift: Ephemerals, DEFAULT_UNPOPULATED_APPINFO).
    /// Prefix match, case-insensitive, so "not populated, this is an app bug" and "(not populated yet?)" both count.
    private static let placeholderPrefixes = ["not populated", "(not populated", "never_populated"]

    /// Placeholder, blank or nil -> nil: the report shows null, never the app's placeholder text.
    public static func nilIfPlaceholder(_ s: String?) -> String? {
        guard let text = s?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
            return nil
        }
        let lower = text.lowercased()
        return placeholderPrefixes.contains { lower.hasPrefix($0) } ? nil : text
    }

    /// AppDelegate.currentTimestamp writes "y-MM-dd HH:mm:ss" + " " + TimeZone.current.identifier (the zone is the
    /// phone's at write time). nil on a placeholder, a missing / unknown zone or a bad date.
    /// Assumes a Gregorian calendar: the app formats with the user locale, so a Buddhist-calendar phone gives a
    /// shifted year here (not checked on such a phone).
    public static func parseHistoryTimeMs(_ s: String?) -> Int64? {
        guard let text = nilIfPlaceholder(s) else {
            return nil
        }
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, let zone = TimeZone(identifier: String(parts[2])) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let date = formatter.date(from: parts[0] + " " + parts[1]) else {
            return nil
        }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// ProcessInfo.ThermalState raw values: nominal 0, fair 1, serious 2, critical 3.
    public static func thermalStateName(rawValue: Int) -> String? {
        switch rawValue {
        case 0: return "nominal"
        case 1: return "fair"
        case 2: return "serious"
        case 3: return "critical"
        default: return nil
        }
    }

    /// UIScreen.brightness is 0...1; anything else is "unknown".
    public static func brightness(raw: Double) -> Double? {
        guard raw.isFinite, raw >= 0, raw <= 1 else {
            return nil
        }
        return raw
    }

    /// True only with the app in front. Background / inactive cannot tell (the lock screen can be lit, another app
    /// can hold the screen), so the rule never says false: a wrong "off" is worse than null.
    public static func screenOnInferred(appState: String) -> Bool? {
        return appState == "foreground" ? true : nil
    }

    /// embedded.mobileprovision is a CMS blob around one XML plist; the plist slice is "<?xml" ... "</plist>".
    public static func extractPlistSlice(from blob: Data) -> Data? {
        guard let start = blob.range(of: Data("<?xml".utf8)),
              let end = blob.range(of: Data("</plist>".utf8), options: .backwards),
              start.lowerBound < end.upperBound else {
            return nil
        }
        return blob.subdata(in: start.lowerBound..<end.upperBound)
    }

    /// Device ids and entitlement values are dropped here on purpose: only a count and key names leave.
    public static func buildProfileSummary(plist: [String: Any]) -> PhoneStateProfileSummary {
        func ms(_ key: String) -> Int64? {
            return (plist[key] as? Date).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
        }
        return PhoneStateProfileSummary(
            creationMs: ms("CreationDate"),
            expirationMs: ms("ExpirationDate"),
            provisionedDeviceCount: (plist["ProvisionedDevices"] as? [Any])?.count,
            entitlementKeys: (plist["Entitlements"] as? [String: Any]).map { Array($0.keys).sorted() }
        )
    }

    /// Files are "<user>_<stream>_<ms>.csv" (DataStorage.name); the stream type may hold "_" (ios_log), the user id
    /// and the ms part do not. Not a data file -> nil.
    public static func streamName(fromFileName name: String) -> String? {
        guard name.hasSuffix(".csv") else {
            return nil
        }
        let parts = name.dropLast(4).split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 3, !parts[0].isEmpty,
              let last = parts.last, !last.isEmpty, last.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        let stream = parts[1..<(parts.count - 1)].joined(separator: "_")
        return stream.isEmpty ? nil : stream
    }

    /// Line 1 of a data file is the RSA-wrapped key, line 2 the encrypted csv header, then one line per row.
    public static func rowCount(newlineCount: Int) -> Int {
        return max(0, newlineCount - 2)
    }

    /// Files above this are not read on a scan (row_count null, row_count_capped true).
    public static let streamScanCapBytes: Int64 = 4_000_000

    public static func shouldScan(sizeBytes: Int64) -> Bool {
        return sizeBytes <= streamScanCapBytes
    }

    /// Per stream: row_count (null when any file was not counted), row_count_capped, last_row_ms (newest file
    /// time; the rows are encrypted, so the collector passes the file mtime), file_count.
    public static func aggregate(files: [PhoneStateStreamFile]) -> [String: [String: Any]] {
        var grouped: [String: [PhoneStateStreamFile]] = [:]
        for file in files {
            if let stream = streamName(fromFileName: file.name) {
                grouped[stream, default: []].append(file)
            }
        }
        var result: [String: [String: Any]] = [:]
        for (stream, group) in grouped {
            let counts = group.compactMap { $0.rowCount }
            let capped = counts.count != group.count
            result[stream] = [
                "row_count": capped ? NSNull() : counts.reduce(0, +) as Any,
                "row_count_capped": capped,
                "last_row_ms": group.map { $0.lastMs }.max() as Any,
                "file_count": group.count,
            ]
        }
        return result
    }

    public static func buildReport(_ i: PhoneStateInputs) -> [String: Any] {
        var report: [String: Any] = [:]
        report["schema_version"] = schemaVersion
        report["report_time_ms"] = value(i.nowMs)
        report["reason"] = value(i.reason)
        report["app"] = [
            "state": value(i.appState),
            "last_became_active_ms": value(i.lastBecameActiveMs),
            "last_entered_background_ms": value(i.lastEnteredBackgroundMs),
            "idle_timer_disabled": value(i.idleTimerDisabled),
            "keep_screen_on_env": value(i.keepScreenOnEnv),
            "animations_enabled": value(i.animationsEnabled),
            // keys only, env values could hold anything
            "launch_env_keys": value(i.launchEnvKeys?.sorted()),
            "last_start_ms": value(parseHistoryTimeMs(i.lastStartText)),
            "last_will_terminate_ms": value(parseHistoryTimeMs(i.lastWillTerminateText)),
            "last_memory_warning_ms": value(parseHistoryTimeMs(i.lastMemoryWarningText)),
            "last_successful_login_ms": value(parseHistoryTimeMs(i.lastSuccessfulLoginText)),
            "debugger_attached": value(i.debuggerAttached),
            "icon_badge": value(i.iconBadge),
        ] as [String: Any]
        report["network"] = networkSection(i)
        report["permission"] = [
            "location": value(i.locationPermission),
            "location_accuracy": value(i.locationAccuracy),
            "notification": value(nilIfPlaceholder(i.notificationPermission)),
            "microphone": value(i.microphonePermission),
            "background_refresh": value(nilIfPlaceholder(i.backgroundRefresh)),
        ] as [String: Any]
        report["power"] = [
            "battery_level": value(i.batteryLevelRaw.flatMap { batteryLevel(raw: $0) }),
            "battery_state": value(i.batteryState),
            "low_power_mode": value(i.lowPowerMode),
        ] as [String: Any]
        var locked: Bool?
        if let available = i.protectedDataAvailable, let state = i.appState {
            locked = lockedInferred(protectedDataAvailable: available, appState: state)
        }
        report["device"] = [
            "protected_data_available": value(i.protectedDataAvailable),
            "locked_inferred": value(locked),
            "os_version": value(i.osVersion),
            "thermal_state": value(i.thermalStateRaw.flatMap { thermalStateName(rawValue: $0) }),
        ] as [String: Any]
        report["screen"] = [
            "brightness": value(i.screenBrightnessRaw.flatMap { brightness(raw: $0) }),
            "on_inferred": value(i.appState.flatMap { screenOnInferred(appState: $0) }),
        ] as [String: Any]
        report["build"] = [
            "expiration_ms": value(i.buildExpirationMs),
            "creation_ms": value(i.buildCreationMs),
            "provisioned_device_count": value(i.buildProvisionedDeviceCount),
            "entitlement_keys": value(i.buildEntitlementKeys?.sorted()),
        ] as [String: Any]
        report["streams"] = value(i.streams)
        report["ui"] = ["top_screen": value(i.topScreen)] as [String: Any]
        report["sensors"] = ["available": value(i.sensorsAvailable)] as [String: Any]
        report["files"] = [
            "currentdata": value(i.currentDataFiles.map(fileList)),
            "uploaddata": value(i.uploadDataFiles.map(fileList)),
            "dev_state": value(i.devStateFiles.map(fileList)),
        ] as [String: Any]
        var counts: [String: Int]?
        if let current = i.currentDataCount, let upload = i.uploadDataCount {
            counts = ["currentdata": current, "uploaddata": upload]
        }
        report["study"] = [
            "loaded": value(i.studyLoaded),
            "file_counts": value(counts),
        ] as [String: Any]
        report["push"] = [
            "last_foreground_ms": value(i.lastForegroundPushMs),
            "last_background_ms": value(i.lastBackgroundPushMs),
        ] as [String: Any]
        return report
    }

    /// Sorted keys so the file diffs cleanly; throws only on a non-JSON value (a bug).
    public static func serialize(_ report: [String: Any]) throws -> Data {
        return try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
    }

    // MARK: private

    // nil -> JSON null, so every key is always present and a reader can tell "not read" from "missing"
    private static func value(_ any: Any?) -> Any {
        return any ?? NSNull()
    }

    private static func fileList(_ files: [PhoneStateFile]) -> [[String: Any]] {
        return files.map { ["name": $0.name, "size_bytes": $0.sizeBytes, "age_s": $0.ageSeconds] }
    }

    private static func networkSection(_ i: PhoneStateInputs) -> [String: Any] {
        var pathClassValue: String?
        var airplane: Bool?
        if let types = i.networkInterfaces {
            pathClassValue = pathClass(interfaceTypes: types)
            if let satisfied = i.networkIsSatisfied {
                airplane = inferAirplane(isSatisfied: satisfied, interfaceTypes: types)
            }
        }
        return [
            "path_class": value(pathClassValue),
            "reachable": value(i.networkIsSatisfied),
            "status_raw": value(i.networkStatusRaw),
            "expensive": value(i.networkExpensive),
            "interfaces": value(i.networkInterfaces),
            "airplane_inferred": value(airplane),
        ]
    }
}
