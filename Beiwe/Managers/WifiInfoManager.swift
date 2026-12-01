import BeiweCore
import CoreLocation
import Foundation
import NetworkExtension
import UIKit

let wifi_headers = WifiInfoLogic.wifiCsvHeaders

extension Notification.Name {
    /// Posted by NetworkAccessMonitor when the path became Wi-Fi from another known state.
    static let networkChangedToWifi = Notification.Name("org.beiwe.networkChangedToWifi")
    /// Posted by AppDelegate.applicationWillEnterForeground.
    static let appWillEnterForeground = Notification.Name("org.beiwe.appWillEnterForeground")
}

/// The connected-network Wi-Fi stream (file word wifiLog, backend stream WIFI). Registered only when
/// WifiInfoLogic.collectionEnabled; the rules (when to sample, the row, the hash) live in BeiweCore.
/// Triggers: its own 10 s tick (timer rule), a change to Wi-Fi, app to foreground. None fire while the app is suspended.
/// All state is touched only on WIFI_INFO_QUEUE; the NEHotspotNetwork completion hops onto it at once.
class WifiInfoManager: DataServiceProtocol {
    let storeType = "wifiLog"
    var dataStorage: DataStorage

    private let frequencySeconds: Int
    private let useAnonymizedHashing: Bool

    // only on WIFI_INFO_QUEUE
    private var collecting = false
    /// moves on every start, pause and new fetch, so a completion of an older fetch is dropped (BD13 family)
    private var token = 0
    private var lastSampleMs: Int64?
    private var fetchStartedMs: Int64?
    private var lastReason: WifiUnavailableReason?
    private var hashing: WifiHashing?
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    /// A settings change rebuilds the whole service list, so these two are fixed for this instance.
    init(frequencySeconds: Int, useAnonymizedHashing: Bool) {
        self.frequencySeconds = frequencySeconds
        self.useAnonymizedHashing = useAnonymizedHashing
        self.dataStorage = DataStorageManager.sharedInstance.createStore(self.storeType, headers: wifi_headers)
    }

    /// protocol function
    func initCollecting() -> Bool {
        return true
    }

    /// protocol function
    func startCollecting() {
        WIFI_INFO_QUEUE.async {
            self.stop()
            self.collecting = true
            self.token += 1
            let tick = DispatchSource.makeTimerSource(queue: WIFI_INFO_QUEUE)
            // the first tick is the first sample (nothing sampled yet)
            tick.schedule(deadline: .now(), repeating: .seconds(WifiInfoLogic.minimumFrequencySeconds))
            tick.setEventHandler { [weak self] in self?.sample(.timer) }
            tick.resume()
            self.timer = tick
            for (name, trigger) in [(Notification.Name.networkChangedToWifi, WifiSampleTrigger.wifiChanged),
                                    (Notification.Name.appWillEnterForeground, WifiSampleTrigger.foreground)] {
                // the posting thread only hops to our queue: the reachability queue must not block
                self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    WIFI_INFO_QUEUE.async { self?.sample(trigger) }
                })
            }
            AppEventManager.sharedInstance.logAppEvent(event: "wifi_on", msg: "Wifi collection on")
        }
    }

    /// protocol function
    func pauseCollecting() {
        WIFI_INFO_QUEUE.async {
            self.stop()
            AppEventManager.sharedInstance.logAppEvent(event: "wifi_off", msg: "Wifi collection off")
        }
    }

    /// protocol function
    func finishCollecting() {
        // reset on the same queue, after the stop, so no late row reopens the file
        WIFI_INFO_QUEUE.async {
            self.stop()
            AppEventManager.sharedInstance.logAppEvent(event: "wifi_off", msg: "Wifi collection off")
            self.dataStorage.reset()
        }
    }

    func createNewFile() {
        WIFI_INFO_QUEUE.async { self.dataStorage.reset() }
    }

    func flush() {
        // rows are written as they come
    }

    // MARK: on WIFI_INFO_QUEUE

    private func stop() {
        collecting = false
        token += 1  // drops a fetch still outstanding
        fetchStartedMs = nil
        timer?.cancel()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func sample(_ trigger: WifiSampleTrigger) {
        guard collecting else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard !WifiInfoLogic.fetchOutstanding(startedMs: fetchStartedMs, nowMs: nowMs),
              WifiInfoLogic.shouldSample(trigger: trigger, lastSampleMs: lastSampleMs, nowMs: nowMs, frequencySeconds: frequencySeconds)
        else { return }
        lastSampleMs = nowMs  // failed attempts count too, so no network does not mean a fetch every tick
        fetchStartedMs = nowMs
        token += 1
        let fetchToken = token
        // nil without precise location, without the entitlement, off Wi-Fi, and always on the simulator
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            let bssid = network?.bssid
            WIFI_INFO_QUEUE.async { self?.fetchFinished(fetchToken: fetchToken, bssid: bssid) }
        }
    }

    private func fetchFinished(fetchToken: Int, bssid: String?) {
        guard WifiInfoLogic.completionIsCurrent(fetchToken: fetchToken, currentToken: token, collecting: collecting) else { return }
        fetchStartedMs = nil
        let lm = CLLocationManager()  // read-only, no delegate, no prompt
        let status = lm.authorizationStatus
        let locationOk = WifiInfoLogic.locationAllowsWifiInfo(
            authorized: status == .authorizedAlways || status == .authorizedWhenInUse,
            fullAccuracy: lm.accuracyAuthorization == .fullAccuracy)
        let hashing = self.hashing ?? makeHashing()
        self.hashing = hashing
        let outcome = WifiInfoLogic.sampleOutcome(bssid: bssid, locationAllowsWifiInfo: locationOk,
                                                  timestampMs: Int64(Date().timeIntervalSince1970 * 1000), hashing: hashing)
        var current: WifiUnavailableReason?
        switch outcome {
        case .row(let row):
            dataStorage.store(row)
        case .unavailable(let reason):
            current = reason
        }
        if let toLog = WifiInfoLogic.unavailableReasonToLog(current: current, last: lastReason) {
            // never the BSSID or a hash
            AppEventManager.sharedInstance.logAppEvent(event: "wifi_info_unavailable", msg: toLog.logMessage)
        }
        lastReason = current
    }

    private func makeHashing() -> WifiHashing {
        let parameters = WifiHashParametersStore.loadOrCreate(defaults: .standard) { count in
            var bytes = [UInt8](repeating: 0, count: count)
            let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
            precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
            return bytes
        }
        return WifiInfoLogic.hashing(useAnonymizedHashing: useAnonymizedHashing, parameters: parameters)
    }
}
