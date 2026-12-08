import Foundation

public enum HeartbeatLogic {
    /// Whether a heartbeat may be sent, from the wall-clock seconds since the last one.
    /// One second of earliness is allowed: a tick at 299.999 s would otherwise double the period.
    /// A negative value means the clock moved back since the last heartbeat (BD30): send, never wait it out.
    public static func heartbeatDue(secondsSincePrior: Double, intervalSeconds: Double = 300) -> Bool {
        return secondsSincePrior < 0 || !(secondsSincePrior < intervalSeconds - 1)
    }
}
