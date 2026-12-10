import Foundation

public enum SensorDataLogic {
    /// CoreMotion timestamps are seconds since device boot (uptime). The managers keep `offsetSince1970` (wall clock minus uptime at
    /// start of the recording cycle) and write epoch milliseconds. Truncated, not rounded, as the sensors always have been.
    public static func sensorTimestampMs(uptimeSeconds: Double, offsetSince1970: Double) -> Int64 {
        return Int64((uptimeSeconds + offsetSince1970) * 1000)
    }

    /// BD7: the managers call this when a sample arrives, with the offset of the current recording session, and cache
    /// the result. A later session resets the offset, so converting in `flush()` would move buffered samples.
    public static func sampleWallTimeSeconds(sampleUptime: Double, offset: Double) -> Double {
        return sampleUptime + offset
    }

    /// Row time for a cached wall-clock sample; `flush()` writes this and adds no offset. Truncated like `sensorTimestampMs`.
    public static func wallTimeMs(wallTimeSeconds: Double) -> Int64 {
        return Int64(wallTimeSeconds * 1000)
    }
}
