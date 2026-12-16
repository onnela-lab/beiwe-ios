import BeiweCore
import Foundation
import Network
import SystemConfiguration.CaptiveNetwork

let reachability_headers = [
    "timestamp",
    "event",
]

extension Notification.Name {
    /// Posted when the network changes to a usable state (wifi or cellular) from another state, not at launch.
    static let networkBecameAvailable = Notification.Name("org.beiwe.networkBecameAvailable")
}

/// Uses NWPathMonitor to provide the current network state (wifi / cellular / unreachable).
///
/// Integrates with the most recently attached ReachabilityManager to record that data stream.
/// Path updates, attach and detach all run on BACKGROUND_DEVICE_INFO_FAST_QUEUE (one serial queue), so the row logic
/// needs no lock; only the published state is read from other threads.
class NetworkAccessMonitor {
    static let monitor = NWPathMonitor()

    // only touched on BACKGROUND_DEVICE_INFO_FAST_QUEUE
    private static var reachabilityManager: ReachabilityManager?
    /// what this launch last wrote to the stream, nil = nothing yet
    private static var lastRecorded: NetworkState?

    // nil until the first path update: no row and no upload from a guess
    private static let stateLock = NSLock()
    private static var seenState: NetworkState?

    /// the state for the upload check and the heartbeat; unreachable until the first path update
    static var state: NetworkState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return seenState ?? .unreachable
    }

    /// Tests only: force the published state (nil = no path update yet); returns the old one to restore.
    @discardableResult
    static func setStateForTests(_ new: NetworkState?) -> NetworkState? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let old = seenState
        seenState = new
        return old
    }

    /// our static init function (I believe this has to be called from on the main thread.)
    static func start_monitor() {
        NetworkAccessMonitor.monitor.pathUpdateHandler = { (update: NWPath) in
            NetworkAccessMonitor.pathUpdateHandler(update)
        }
        
        // this gets calls pathUpdateHandler basically immediately.
        self.monitor.start(queue: BACKGROUND_DEVICE_INFO_FAST_QUEUE)
    }
    
    // the callback for the NWPathMonitor, runs on BACKGROUND_DEVICE_INFO_FAST_QUEUE
    static func pathUpdateHandler(_ update: NWPath) {
        let new = ReachabilityManagerLogic.networkState(isSatisfied: update.status == .satisfied, isExpensive: update.isExpensive)
        stateLock.lock()
        let old = seenState
        seenState = new
        stateLock.unlock()
        record_if_changed()
        if ReachabilityManagerLogic.networkCameUp(from: old, to: new) {
            // observers must not block this queue
            NotificationCenter.default.post(name: .networkBecameAvailable, object: nil)
        }
    }

    /// A manager starts collecting (fresh registration, resume after a pause): write the state it missed, if any.
    static func attach(_ manager: ReachabilityManager) {
        BACKGROUND_DEVICE_INFO_FAST_QUEUE.async {
            reachabilityManager = manager
            record_if_changed()
        }
    }

    /// `forgetLastRecorded`: the stream ended (study over), so the next one starts with a row again.
    static func detach(forgetLastRecorded: Bool = false) {
        BACKGROUND_DEVICE_INFO_FAST_QUEUE.async {
            reachabilityManager = nil
            if forgetLastRecorded { lastRecorded = nil }
        }
    }

    // write the current state if it differs from the last row written; lastRecorded moves only when a row was stored
    private static func record_if_changed() {
        guard let reachabilityManager = reachabilityManager else { return }
        stateLock.lock()
        let current = seenState
        stateLock.unlock()
        guard let row = ReachabilityManagerLogic.reachabilityStateToRecord(state: current, lastRecorded: lastRecorded) else { return }
        reachabilityManager.dataStorage.store([
            String(Int64(Date().timeIntervalSince1970 * 1000)),
            row,
        ])
        lastRecorded = current
    }
}


/// Reachability - uses a delegate pattern
class ReachabilityManager: DataServiceProtocol {
    // tHe basics
    let storeType = "reachability"
    var dataStorage: DataStorage
    
    init() {
        self.dataStorage = DataStorageManager.sharedInstance.createStore(self.storeType, headers: reachability_headers)
    }
    
    /// protocol function
    func initCollecting() -> Bool {
        // reachability doesn't use timers, just turn it on.
        NetworkAccessMonitor.attach(self)
        return true
    }

    /// protocol function
    func startCollecting() {
        // print("Turning \(self.storeType) collection on")
        NetworkAccessMonitor.attach(self)
        AppEventManager.sharedInstance.logAppEvent(event: "reachability_on", msg: "Reachability collection on")
    }

    /// protocol function
    func pauseCollecting() {
        // print("Pausing \(self.storeType) collection")
        NetworkAccessMonitor.detach()
        AppEventManager.sharedInstance.logAppEvent(event: "reachability_off", msg: "Reachability collection off")
    }

    /// protocol function
    func finishCollecting() {
        // print("Finishing \(self.storeType) collection")
        self.pauseCollecting()
        NetworkAccessMonitor.detach(forgetLastRecorded: true)
        self.dataStorage.reset()
    }
    
    func createNewFile() {
        self.dataStorage.reset()
    }
    
    func flush() {
        // ReachabilityManager does not have potentially intensive write operations, it
        // writes it's data immediately.
    }
}

//##############################################################################################////
///////////////// Mechanisms of Determining Wifi vs Cellular Network Status ////////////////////////
//##############################################################################################////

/// NWPathMonitor - we went with this because it is native.
/// (I think the distinction of "expensive" is because a wifi connection
/// can be marked as "expensive" in the use case of a cellular hotspot. It's still strange.)
// this appears to be the/a ~new (ios 12+) mechanism to check network status.
// its one of the lesser answers on
// https://stackoverflow.com/questions/30743408/check-for-internet-connection-with-swift
// Unfortunately it seems to have the same problem as every other mechanism, e.g. while
// it is easy to identify that you are on wifi it is extremely difficult to tell
// when you have an active internet connection other than by making a network request.
// import Network
// struct Internet {
//     private static let monitor = NWPathMonitor()
// 
//     static var active = false  // this always returns true
//     static var expensive = false  // true when wifi is off
// 
//     /// Monitors internet connectivity changes. Updates with every change in connectivity.
//     /// Updates variables for availability and if it's expensive (cellular).
//     static func start() {
//         guard self.monitor.pathUpdateHandler == nil else { return }
// 
//         self.monitor.pathUpdateHandler = { (update: NWPath) in
//             Internet.active = update.status == .satisfied ? true : false
//             print("Internet.active:", Internet.active)
//             Internet.expensive = update.isExpensive ? true : false
//             print("Internet.expensive:", Internet.expensive)
//         }
//         self.monitor.start(queue: BACKGROUND_DEVICE_INFO_FAST_QUEUE)
//     }
// }

/// AlamoFire
// AlamoFire provides a mechanism to check network status. It is quite convenient, but yet again
// doesn't correctly determine "do I have an internet connection."
// On a code level.... why on earth is NetworkReachabilityManager() optional?
// (uses SystemConfiguration under the covers)
// import Alamofire
// func a_func() {
//     let network_reachability_manager = NetworkReachabilityManager()!
//     // always returns true:
//     print("alamofire isReachable:", network_reachability_manager.isReachable)
//     // false wthen on wifi
//     print("alamofire isReachableOnWWAN:", network_reachability_manager.isReachableOnWWAN)
//     // true when on wifi
//     print("alamofire isReachableOnEthernetOrWiFi:",
//           network_reachability_manager.isReachableOnEthernetOrWiFi)
// }

/// Use SystemConfiguration Raw to get the wifi address
// This does get us the datapoint we need - it returns Nil when there is no wifi.
// Literally this code is not about having an internet connection, it is just about being on wifi.
// Must execute on the main thread.
// import SystemConfiguration.CaptiveNetwork
// func a_func() -> String? {
//     var ssid: String?
//     if let interfaces = CNCopySupportedInterfaces() as NSArray? {
//         for interface in interfaces {
//             if let interfaceInfo = CNCopyCurrentNetworkInfo(interface as! CFString) as NSDictionary? {
//                 ssid = interfaceInfo[kCNNetworkInfoKeySSID as String] as? String
//                 break
//             }
//         }
//     }
//     return ssid
// }
