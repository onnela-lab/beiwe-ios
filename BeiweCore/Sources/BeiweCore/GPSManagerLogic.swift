import Foundation

/// Random source is injectable so tests can seed it.
public typealias GpsFuzzRandom = (ClosedRange<Double>) -> Double

/// Generated offsets are never 0, so 0.0 means "unset". Fills unset offsets when fuzzing is on (matches Android's lazy
/// generation); set offsets are kept, including across fuzzing being turned off and on again.
public struct GpsFuzzOffsets {
    public var lat: Double
    public var lng: Double
    public var generated: Bool

    public init(lat: Double, lng: Double, generated: Bool) {
        self.lat = lat
        self.lng = lng
        self.generated = generated
    }
}

public enum GPSManagerLogic {
    /// gps csv header, in column order; the backend (REFERENCE_UPLOAD_HEADERS, IOS_API) matches it exactly.
    public static let gpsCsvHeaders = [
        "timestamp",
        "latitude",
        "longitude",
        "altitude",
        "accuracy",
    ]

    /// One gps csv row. Latitude and longitude are written as given, so apply fuzzing before calling.
    public static func gpsRow(timestampMs: Int64, latitude: Double, longitude: Double, altitude: Double, horizontalAccuracy: Double) -> [String] {
        return [
            String(timestampMs),
            String(latitude),
            String(longitude),
            String(altitude),
            String(horizontalAccuracy),
        ]
    }

    public static let systemGpsFuzzRandom: GpsFuzzRandom = { Double.random(in: $0) }

    /// Random offset in -1...1, never in -0.2...0.2 (a near-zero offset would barely hide anything).
    public static func generateGpsLatitudeOffset(random: GpsFuzzRandom = systemGpsFuzzRandom) -> Double {
        var ran = random(-1 ... 1)
        while ran <= 0.2 && ran >= -0.2 {
            ran = random(-1 ... 1)
        }
        return ran
    }

    /// Random offset in -180...180, never in -10...10.
    public static func generateGpsLongitudeOffset(random: GpsFuzzRandom = systemGpsFuzzRandom) -> Double {
        var ran = random(-180 ... 180)
        while ran <= 10 && ran >= -10 {
            ran = random(-180 ... 180)
        }
        return ran
    }

    public static func ensureGpsFuzzOffsets(lat: Double, lng: Double, fuzzOn: Bool, random: GpsFuzzRandom = systemGpsFuzzRandom) -> GpsFuzzOffsets {
        guard fuzzOn else { return GpsFuzzOffsets(lat: lat, lng: lng, generated: false) }
        let newLat = lat == 0.0 ? generateGpsLatitudeOffset(random: random) : lat
        let newLng = lng == 0.0 ? generateGpsLongitudeOffset(random: random) : lng
        return GpsFuzzOffsets(lat: newLat, lng: newLng, generated: newLat != lat || newLng != lng)
    }

    /// Output is always a valid coordinate. Latitude past a pole is reflected (180 - lat) and the longitude turned half a
    /// circle, as a point going over the pole comes down on the far side; clamping would pile points on the pole line.
    /// One reflection is enough as |latOffset| <= 1. The longitude wrap adds multiples of 360 + 180 so the truncating
    /// remainder is never negative (offsets reach -180, input -180: lng + off >= -360), then subtracts 180 -> [-180, 180).
    /// (1260 = 360*3 + 180)
    public static func applyGpsFuzz(lat: Double, lng: Double, latOffset: Double, lngOffset: Double) -> (lat: Double, lng: Double) {
        var newLat = lat + latOffset
        var newLng = lng + lngOffset
        if newLat > 90.0 {
            newLat = 180.0 - newLat
            newLng += 180.0
        } else if newLat < -90.0 {
            newLat = -180.0 - newLat
            newLng += 180.0
        }
        return (newLat, (newLng + 1260.0).truncatingRemainder(dividingBy: 360.0) - 180.0)
    }
}
