import BeiweCore
import XCTest

// backend beiwe-backend constants/data_processing_constants.py REFERENCE_UPLOAD_HEADERS[DEVICEMOTION][IOS_API]
private let backendHeader = "timestamp,roll,pitch,yaw,rotation_rate_x,rotation_rate_y,rotation_rate_z,gravity_x,gravity_y,gravity_z,"
    + "user_accel_x,user_accel_y,user_accel_z,magnetic_field_calibration_accuracy,magnetic_field_x,magnetic_field_y,magnetic_field_z"

// values 1...15 in column order, so a swapped column shows as a wrong number
private let sequential = DeviceMotionValues(
    roll: 1, pitch: 2, yaw: 3, rotationRateX: 4, rotationRateY: 5, rotationRateZ: 6,
    gravityX: 7, gravityY: 8, gravityZ: 9, userAccelX: 10, userAccelY: 11, userAccelZ: 12,
    magneticFieldX: 13, magneticFieldY: 14, magneticFieldZ: 15)

class DeviceMotionRowTests: XCTestCase {
    // the backend matches the header text exactly; this is its constant
    func testHeaderMatchesTheBackendConstant() {
        AssertEqual(DeviceMotionManagerLogic.deviceMotionCsvHeaders.joined(separator: ","), backendHeader)
    }

    // a row with a different column count than the header shifts every later column in the backend's parse
    func testRowHasOneValuePerHeaderColumn() {
        AssertEqual(DeviceMotionManagerLogic.deviceMotionRow(timestampMs: 1, values: sequential, fieldAccuracy: "high").count, DeviceMotionManagerLogic.deviceMotionCsvHeaders.count)
    }

    // each value lands under its own header name; the accuracy word sits after user_accel_z and before magnetic_field_x
    func testEachValueIsUnderItsHeaderName() {
        let row = DeviceMotionManagerLogic.deviceMotionRow(timestampMs: 1700000000123, values: sequential, fieldAccuracy: "medium")
        AssertEqual(row, ["1700000000123", "1.0", "2.0", "3.0", "4.0", "5.0", "6.0", "7.0", "8.0", "9.0", "10.0", "11.0", "12.0",
                          "medium", "13.0", "14.0", "15.0"])
        AssertEqual(DeviceMotionManagerLogic.deviceMotionCsvHeaders[13], "magnetic_field_calibration_accuracy")
    }
}
