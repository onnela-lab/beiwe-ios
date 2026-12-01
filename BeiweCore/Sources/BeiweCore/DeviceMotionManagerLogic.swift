import Foundation

/// The numbers of one CoreMotion device-motion reading, copied out of the sensor object so the row can be built and tested without it.
public struct DeviceMotionValues {
    public let roll: Double
    public let pitch: Double
    public let yaw: Double
    public let rotationRateX: Double
    public let rotationRateY: Double
    public let rotationRateZ: Double
    public let gravityX: Double
    public let gravityY: Double
    public let gravityZ: Double
    public let userAccelX: Double
    public let userAccelY: Double
    public let userAccelZ: Double
    public let magneticFieldX: Double
    public let magneticFieldY: Double
    public let magneticFieldZ: Double

    public init(roll: Double, pitch: Double, yaw: Double,
                rotationRateX: Double, rotationRateY: Double, rotationRateZ: Double,
                gravityX: Double, gravityY: Double, gravityZ: Double,
                userAccelX: Double, userAccelY: Double, userAccelZ: Double,
                magneticFieldX: Double, magneticFieldY: Double, magneticFieldZ: Double) {
        self.roll = roll
        self.pitch = pitch
        self.yaw = yaw
        self.rotationRateX = rotationRateX
        self.rotationRateY = rotationRateY
        self.rotationRateZ = rotationRateZ
        self.gravityX = gravityX
        self.gravityY = gravityY
        self.gravityZ = gravityZ
        self.userAccelX = userAccelX
        self.userAccelY = userAccelY
        self.userAccelZ = userAccelZ
        self.magneticFieldX = magneticFieldX
        self.magneticFieldY = magneticFieldY
        self.magneticFieldZ = magneticFieldZ
    }
}

public enum DeviceMotionManagerLogic {
    /// devicemotion csv header, in column order; the backend (REFERENCE_UPLOAD_HEADERS, IOS_API) rejects or misreads files whose header differs.
    public static let deviceMotionCsvHeaders = [
        "timestamp",
        "roll",
        "pitch",
        "yaw",
        "rotation_rate_x",
        "rotation_rate_y",
        "rotation_rate_z",
        "gravity_x",
        "gravity_y",
        "gravity_z",
        "user_accel_x",
        "user_accel_y",
        "user_accel_z",
        "magnetic_field_calibration_accuracy",
        "magnetic_field_x",
        "magnetic_field_y",
        "magnetic_field_z",
    ]

    /// One devicemotion csv row, columns in `deviceMotionCsvHeaders` order. The field accuracy column sits between user_accel and
    /// magnetic_field, not at the end, and is text (the app maps CoreMotion's enum to words).
    public static func deviceMotionRow(timestampMs: Int64, values: DeviceMotionValues, fieldAccuracy: String) -> [String] {
        return [
            String(timestampMs),
            String(values.roll),
            String(values.pitch),
            String(values.yaw),
            String(values.rotationRateX),
            String(values.rotationRateY),
            String(values.rotationRateZ),
            String(values.gravityX),
            String(values.gravityY),
            String(values.gravityZ),
            String(values.userAccelX),
            String(values.userAccelY),
            String(values.userAccelZ),
            fieldAccuracy,
            String(values.magneticFieldX),
            String(values.magneticFieldY),
            String(values.magneticFieldZ),
        ]
    }
}
