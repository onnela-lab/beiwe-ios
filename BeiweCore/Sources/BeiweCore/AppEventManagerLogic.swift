import Foundation

public enum AppEventManagerLogic {
    /// One ios_log row. Column order must match `app_event_headers` (timestamp, launchId, memory, battery, event, msg, d1, d2, d3, d4);
    /// the backend reads columns by position, and d4 is the per-launch event counter.
    public static func appEventRow(timestampMs: Int64, launchId: String, memoryUsage: String, batteryLevel: String,
                            event: String, msg: String, d1: String, d2: String, d3: String, eventCount: Int) -> [String] {
        return [
            String(timestampMs),
            launchId,
            memoryUsage,
            batteryLevel,
            event,
            msg,
            d1,
            d2,
            d3,
            String(eventCount),
        ]
    }
}
