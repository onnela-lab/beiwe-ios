import Foundation

public enum PowerStateManagerLogic {
    /// power state csv header, in column order; the backend (REFERENCE_UPLOAD_HEADERS, IOS_API) matches it exactly.
    public static let powerStateCsvHeaders = [
        "timestamp",
        "event",
        "level",
    ]

    /// Event word for a lock-state change; the backend reads these words from the event column.
    public static func lockStateEvent(isLocked: Bool) -> String {
        return isLocked ? "Locked" : "Unlocked"
    }

    /// One power state csv row; battery level is UIDevice's Float (-1.0 when unknown), written with Float's own formatting.
    public static func powerStateRow(timestampMs: Int64, event: String, batteryLevel: Float) -> [String] {
        return [String(timestampMs), event, String(batteryLevel)]
    }
}
