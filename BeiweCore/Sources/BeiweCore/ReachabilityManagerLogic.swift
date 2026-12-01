import Foundation

public enum ReachabilityManagerLogic {
    /// The reachability row to write for a path update, nil when nothing changed since the last one.
    /// Only the cellular flag is known here: an unsatisfied path (no network) reads as not cellular and so as "wifi" (BD11).
    public static func reachabilityStateToRecord(isFirstRun: Bool, isCellular: Bool, priorIsCellular: Bool) -> String? {
        guard isFirstRun || isCellular != priorIsCellular else { return nil }
        return isCellular ? "cellular" : "wifi"
    }
}
