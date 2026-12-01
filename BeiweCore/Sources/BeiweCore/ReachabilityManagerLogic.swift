import Foundation

/// Network state as written to the reachability stream (rawValue is the CSV value) and read by the upload gate.
public enum NetworkState: String {
    case wifi
    case cellular
    case unreachable
}

public enum ReachabilityManagerLogic {
    /// An unsatisfied path (airplane mode, no signal, requiresConnection) is `unreachable` whatever isExpensive says (BD11).
    /// A satisfied expensive path is `cellular`, which includes a personal hotspot over Wi-Fi (Apple marks it expensive).
    public static func networkState(isSatisfied: Bool, isExpensive: Bool) -> NetworkState {
        guard isSatisfied else { return .unreachable }
        return isExpensive ? .cellular : .wifi
    }

    /// The reachability row to write now, nil when nothing is to be written.
    /// `state` is nil until the first path update was seen (no row from a guess). `lastRecorded` is what this launch last
    /// wrote, nil = nothing yet, so the first row is written as soon as a manager exists, and a change while paused is caught up.
    public static func reachabilityStateToRecord(state: NetworkState?, lastRecorded: NetworkState?) -> String? {
        guard let state = state, state != lastRecorded else { return nil }
        return state.rawValue
    }

    /// A change to a usable network (from another state): the upload pass that was skipped can run now.
    public static func networkCameUp(from old: NetworkState?, to new: NetworkState) -> Bool {
        guard let old = old, old != new else { return false }
        return new != .unreachable
    }
}

extension ReachabilityManagerLogic {
    /// The path just became Wi-Fi from another known state (not the first update at launch: the Wi-Fi service samples at start).
    public static func changedToWifi(from old: NetworkState?, to new: NetworkState) -> Bool {
        guard let old = old else { return false }
        return new == .wifi && old != .wifi
    }
}
