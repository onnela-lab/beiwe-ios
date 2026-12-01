import Foundation

/// gps csv header, in column order; the backend (REFERENCE_UPLOAD_HEADERS, IOS_API) matches it exactly.
public let gpsCsvHeaders = [
    "timestamp",
    "latitude",
    "longitude",
    "altitude",
    "accuracy",
]

/// One gps csv row. Latitude and longitude are written as given, so apply fuzzing before calling.
public func gpsRow(timestampMs: Int64, latitude: Double, longitude: Double, altitude: Double, horizontalAccuracy: Double) -> [String] {
    return [
        String(timestampMs),
        String(latitude),
        String(longitude),
        String(altitude),
        String(horizontalAccuracy),
    ]
}
