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

    public init() {}
}

/// Pure logic of the dev-only phone-state report (JSON file in the app container, debug builds only).
/// Keys are platform-neutral snake_case; times are unix ms ints; no Wi-Fi name, device id or study secret.
public enum PhoneStateLogic {
    public static let schemaVersion = 1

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
        ] as [String: Any]
        report["network"] = networkSection(i)
        report["permission"] = [
            "location": value(i.locationPermission),
            "location_accuracy": value(i.locationAccuracy),
            "notification": value(i.notificationPermission),
            "microphone": value(i.microphonePermission),
            "background_refresh": value(i.backgroundRefresh),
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
        ] as [String: Any]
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
