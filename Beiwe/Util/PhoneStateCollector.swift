import AVFoundation
import BeiweCore
import CoreLocation
import CoreMotion
import Network
import UIKit

/// Dev-only phone-state report: Documents/dev-state/state.json, rewritten on launch, every 10 s timer tick and on
/// app events. Fields and traps: build/briefs/mPS2a-fields.md; pure logic: BeiweCore PhoneStateLogic.
/// Two gates: compile condition PHONE_STATE_REPORT (Debug2 / Debug configs only, so Release2 has no collector code)
/// and at runtime `-Onone` plus env BEIWE_STATE_REPORT not "0". The file stays in the app container, never uploaded.
#if PHONE_STATE_REPORT
enum PhoneStateCollector {
    static let enabled = PhoneStateLogic.isEnabled(
        debugAssert: _isDebugAssertConfiguration(),
        envValue: ProcessInfo.processInfo.environment["BEIWE_STATE_REPORT"])

    // an existing serial queue, the work is one small file; no new queue in Constants.swift
    private static let writeQueue = BACKGROUND_DEVICE_INFO_QUEUE
    private static let maxListedFiles = 100

    // callers are timer / delegate code that must not block: one lock hold around plain assignments only
    private static let lock = NSLock()
    private static var lastBecameActiveMs: Int64?
    private static var lastEnteredBackgroundMs: Int64?
    private static var lastTickRequest: Date?
    private static var tickWriteInFlight = false

    // main thread only
    private static let locationManager = CLLocationManager()

    // writeQueue only
    private static var directoryReady = false

    // MARK: hooks (no-ops when disabled)

    /// After the database is up (AppDelegate.setupThatDependsOnDatabase).
    static func noteLaunch() {
        guard enabled else { return }
        request(reason: "launch", isTick: false)
    }

    /// TimerManager.runTimerServices, every ~10 s; skipped while the last tick's write is still pending.
    static func noteTick(_ now: Date) {
        guard enabled else { return }
        lock.lock()
        if tickWriteInFlight || (lastTickRequest.map { now.timeIntervalSince($0) < 5 } ?? false) {
            lock.unlock()
            return
        }
        lastTickRequest = now
        tickWriteInFlight = true
        lock.unlock()
        request(reason: "timer", isTick: true)
    }

    /// Names: became_active, entered_background, memory_warning, protected_data_available, protected_data_unavailable.
    static func noteEvent(_ name: String) {
        guard enabled else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        lock.lock()
        if name == "became_active" { lastBecameActiveMs = nowMs }
        if name == "entered_background" { lastEnteredBackgroundMs = nowMs }
        lock.unlock()
        request(reason: "event:" + name, isTick: false)
    }

    // MARK: gather (main) -> build and write (writeQueue)

    private static func request(reason: String, isTick: Bool) {
        if Thread.isMainThread {
            gatherAndWrite(reason: reason, isTick: isTick)
        } else {
            DispatchQueue.main.async { gatherAndWrite(reason: reason, isTick: isTick) }
        }
    }

    /// Only cheap UIKit / permission reads here; the file listing and the write happen off the main thread.
    private static func gatherAndWrite(reason: String, isTick: Bool) {
        var inputs = PhoneStateInputs()
        let now = Date()
        inputs.reason = reason
        inputs.nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let env = ProcessInfo.processInfo.environment

        // PS31: level reads -1 (null in the report) unless monitoring is on
        UIDevice.current.isBatteryMonitoringEnabled = true

        let app = UIApplication.shared
        inputs.appState = PhoneStateLogic.appStateName(rawValue: app.applicationState.rawValue)
        lock.lock()
        inputs.lastBecameActiveMs = lastBecameActiveMs
        inputs.lastEnteredBackgroundMs = lastEnteredBackgroundMs
        lock.unlock()
        inputs.idleTimerDisabled = app.isIdleTimerDisabled
        inputs.keepScreenOnEnv = env["BEIWE_KEEP_SCREEN_ON"]
        inputs.animationsEnabled = UIView.areAnimationsEnabled
        inputs.launchEnvKeys = Array(env.keys)

        readNetwork(into: &inputs)
        readPermissions(into: &inputs)

        inputs.batteryLevelRaw = Double(UIDevice.current.batteryLevel)
        inputs.batteryState = batteryName(UIDevice.current.batteryState)
        inputs.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        inputs.protectedDataAvailable = app.isProtectedDataAvailable
        inputs.topScreen = topScreenName(app)

        inputs.sensorsAvailable = sensorsAvailable(app)

        let study = StudyManager.sharedInstance.currentStudy
        inputs.studyLoaded = study != nil
        let foregroundPush = study?.lastForegroundPushNotificationReceived
        let backgroundPush = study?.lastBackgroundPushNotificationReceived

        writeQueue.async {
            inputs.lastForegroundPushMs = foregroundPush.flatMap(stampMs)
            inputs.lastBackgroundPushMs = backgroundPush.flatMap(stampMs)
            let current = list(DataStorageManager.currentDataDirectory(), now: now)
            let upload = list(DataStorageManager.uploadDataDirectory(), now: now)
            inputs.currentDataFiles = current.files
            inputs.uploadDataFiles = upload.files
            inputs.currentDataCount = current.count
            inputs.uploadDataCount = upload.count
            inputs.devStateFiles = list(directoryURL(), now: now).files
            write(inputs)
            if isTick {
                lock.lock()
                tickWriteInFlight = false
                lock.unlock()
            }
        }
    }

    // the app's one CMMotionManager (Apple advises a single instance)
    private static func sensorsAvailable(_ app: UIApplication) -> [String: Bool]? {
        guard let motion = (app.delegate as? AppDelegate)?.motionManager else { return nil }
        return [
            "accelerometer": motion.isAccelerometerAvailable,
            "gyroscope": motion.isGyroAvailable,
            "magnetometer": motion.isMagnetometerAvailable,
            "device_motion": motion.isDeviceMotionAvailable,
        ]
    }

    private static func readNetwork(into inputs: inout PhoneStateInputs) {
        // own field for reachable: path_class is derived from the interfaces, never from the status (BD11)
        let path = NetworkAccessMonitor.monitor.currentPath
        inputs.networkIsSatisfied = path.status == .satisfied
        inputs.networkStatusRaw = statusName(path.status)
        inputs.networkExpensive = path.isExpensive
        inputs.networkInterfaces = path.availableInterfaces.map { interfaceName($0.type) }
    }

    private static func readPermissions(into inputs: inout PhoneStateInputs) {
        inputs.locationPermission = locationName(locationManager.authorizationStatus)
        inputs.locationAccuracy = locationManager.accuracyAuthorization == .fullAccuracy ? "full" : "reduced"
        inputs.notificationPermission = Ephemerals.notification_permission
        inputs.microphonePermission = microphoneName()
        inputs.backgroundRefresh = Ephemerals.backgroundRefreshStatus
    }

    // MARK: file

    private static func directoryURL() -> URL {
        let documents = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]
        return URL(fileURLWithPath: documents).appendingPathComponent("dev-state")
    }

    // atomic so a reader on the Mac never sees half a file
    private static func write(_ inputs: PhoneStateInputs) {
        do {
            let dir = directoryURL()
            if !directoryReady {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                directoryReady = true
            }
            let data = try PhoneStateLogic.serialize(PhoneStateLogic.buildReport(inputs))
            try data.write(to: dir.appendingPathComponent("state.json"), options: .atomic)
        } catch {
            print("PhoneStateCollector write failed: \(error)")
        }
    }

    /// Newest `maxListedFiles` entries; `count` is the full number.
    private static func list(_ dir: URL, now: Date) -> (files: [PhoneStateFile], count: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else {
            return ([], 0)
        }
        let entries: [(PhoneStateFile, Date)] = urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let modified = values?.contentModificationDate ?? now
            return (PhoneStateFile(
                name: url.lastPathComponent,
                sizeBytes: Int64(values?.fileSize ?? 0),
                ageSeconds: max(0, Int(now.timeIntervalSince(modified)))), modified)
        }
        let newest = entries.sorted { $0.1 > $1.1 }.prefix(maxListedFiles).map { $0.0 }
        return (Array(newest), urls.count)
    }

    // MARK: value mapping

    private static func statusName(_ status: NWPath.Status) -> String {
        switch status {
        case .satisfied: return "satisfied"
        case .unsatisfied: return "unsatisfied"
        case .requiresConnection: return "requires_connection"
        @unknown default: return "unknown"
        }
    }

    private static func interfaceName(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wiredEthernet: return "wired"
        case .loopback: return "loopback"
        default: return "other"
        }
    }

    // same strings as the device status report (ApiManager)
    private static func locationName(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "not_determined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorizedAlways: return "authorized_always"
        case .authorizedWhenInUse: return "authorized_when_in_use"
        @unknown default: return "unknown"
        }
    }

    private static func microphoneName() -> String {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined: return "not_determined"
            case .denied: return "denied"
            case .granted: return "granted"
            @unknown default: return "unknown"
            }
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .undetermined: return "not_determined"
        case .denied: return "denied"
        case .granted: return "granted"
        @unknown default: return "unknown"
        }
    }

    private static func batteryName(_ state: UIDevice.BatteryState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        @unknown default: return "unknown"
        }
    }

    /// Study push stamps are "y-MM-dd HH:mm:ss <time zone id>" (AppDelegate.currentTimestamp); anything else = nil.
    private static func stampMs(_ stamp: String) -> Int64? {
        guard let space = stamp.lastIndex(of: " ") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: String(stamp[stamp.index(after: space)...]))
        formatter.dateFormat = "y-MM-dd HH:mm:ss"
        guard formatter.timeZone != nil, let date = formatter.date(from: String(stamp[..<space])) else { return nil }
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    // MARK: top screen

    private static func topScreenName(_ app: UIApplication) -> String? {
        let scenes = app.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
        guard var top = window?.rootViewController else { return nil }
        // bounded walk: a container cycle must not hang the main thread
        for _ in 0..<20 {
            if let presented = top.presentedViewController {
                top = presented
            } else if let nav = top as? UINavigationController, let visible = nav.visibleViewController, visible !== nav {
                top = visible
            } else if let tabs = top as? UITabBarController, let selected = tabs.selectedViewController {
                top = selected
            } else {
                break
            }
        }
        return String(describing: type(of: top))
    }
}
#else
/// Release build: no collector code, same API so the call sites need no conditions.
enum PhoneStateCollector {
    static func noteLaunch() {}
    static func noteTick(_ now: Date) {}
    static func noteEvent(_ name: String) {}
}
#endif
