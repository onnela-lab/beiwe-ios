import Foundation

public enum SensorDataLogic {
    /// CoreMotion timestamps are seconds since device boot (uptime). The managers keep `offsetSince1970` (wall clock minus uptime at
    /// start of the recording cycle) and write epoch milliseconds. Truncated, not rounded, as the sensors always have been.
    public static func sensorTimestampMs(uptimeSeconds: Double, offsetSince1970: Double) -> Int64 {
        return Int64((uptimeSeconds + offsetSince1970) * 1000)
    }
}
