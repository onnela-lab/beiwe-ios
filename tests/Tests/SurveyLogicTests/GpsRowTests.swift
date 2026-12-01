import BeiweCore
import XCTest

// backend beiwe-backend constants/data_processing_constants.py REFERENCE_UPLOAD_HEADERS[GPS][IOS_API]
private let backendHeader = "timestamp,latitude,longitude,altitude,accuracy"

class GpsRowTests: XCTestCase {
    // the backend matches the header text exactly; this is its constant
    func testHeaderMatchesTheBackendConstant() {
        AssertEqual(GPSManagerLogic.gpsCsvHeaders.joined(separator: ","), backendHeader)
    }

    // a row with a different column count than the header shifts every later column in the backend's parse
    func testRowHasOneValuePerHeaderColumn() {
        let row = GPSManagerLogic.gpsRow(timestampMs: 1, latitude: 2, longitude: 3, altitude: 4, horizontalAccuracy: 5)
        AssertEqual(row.count, GPSManagerLogic.gpsCsvHeaders.count)
    }

    // each value lands under its own header name; accuracy is the horizontal accuracy
    func testEachValueIsUnderItsHeaderName() {
        let row = GPSManagerLogic.gpsRow(timestampMs: 1700000000123, latitude: 42.5, longitude: -71.25, altitude: 12.5, horizontalAccuracy: 65.0)
        AssertEqual(row, ["1700000000123", "42.5", "-71.25", "12.5", "65.0"])
        AssertEqual(GPSManagerLogic.gpsCsvHeaders[4], "accuracy")
    }
}
