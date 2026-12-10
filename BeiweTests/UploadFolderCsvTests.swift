import CoreLocation
import CoreMotion
import XCTest
@testable import Beiwe2

// P5 layer 2, CSV streams: each stream's real manager (or, for GPS, a store made as `initCollecting` makes it)
// writes one row, the file is retired by `createNewFile()` and again by `finishCollecting()`, and exactly one
// `<patient>_<stream>_<ms>.csv` must sit in uploaddata/, decrypting to header + row, with nothing left in currentdata/.
// Hardware streams get their row by filling `datapoints` (what the sensor callback does), not from a sensor.

final class UploadFolderCsvTests: UploadFolderTestCase {
    private enum Retire { case createNewFile, finishCollecting }

    /// Waits for the work the managers hand to other queues on pause / detach (proximity: main, reachability: info queue).
    private func drainQueues() {
        let done = expectation(description: "queues drained")
        DispatchQueue.main.async { BACKGROUND_DEVICE_INFO_FAST_QUEUE.sync { done.fulfill() } }
        wait(for: [done], timeout: 10)
    }

    /// Builds the stream's manager with one row written (not yet in a file we retire), retires the file both ways.
    private func exercise(stream: String, headers: [String], file: StaticString = #filePath, line: UInt = #line,
                          make: () -> DataServiceProtocol) {
        for retire in [Retire.createNewFile, .finishCollecting] {
            UploadStudy.seed()
            let service = make()
            switch retire {
            case .createNewFile: service.createNewFile()
            case .finishCollecting: service.finishCollecting()
            }
            drainQueues()
            guard let name = assertLanded(stream: stream, file: file, line: line) else { return }
            XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "\(retire): other files in uploaddata/",
                           file: file, line: line)
            XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "\(retire): currentdata/ not empty",
                           file: file, line: line)
            let lines = csvLines(name, file: file, line: line)
            XCTAssertEqual(lines.count, 2, "\(retire): header + one row, got \(lines)", file: file, line: line)
            XCTAssertEqual(lines.first, headers.joined(separator: ","), "\(retire): header line", file: file, line: line)
        }
    }

    func testAccelerometerFileReachesUploadFolder() {
        exercise(stream: "accel", headers: accelerometer_headers) {
            let manager = AccelerometerManager()
            manager.datapoints.append(AccelerometerDataPoint(timestamp: 1.0, accuracy: 0, x: 0.1, y: 0.2, z: 0.3))
            return manager
        }
    }

    func testGyroFileReachesUploadFolder() {
        exercise(stream: "gyro", headers: headers) {
            let manager = GyroManager()
            manager.datapoints.append(GyroDataPoint(timestamp: 1.0, x: 0.1, y: 0.2, z: 0.3))
            return manager
        }
    }

    func testMagnetometerFileReachesUploadFolder() {
        exercise(stream: "magnetometer", headers: magnetometer_headers) {
            let manager = MagnetometerManager()
            manager.datapoints.append(MagnetometerDataPoint(timestamp: 1.0, x: 0.1, y: 0.2, z: 0.3))
            return manager
        }
    }

    func testDeviceMotionFileReachesUploadFolder() {
        exercise(stream: "devicemotion", headers: device_motion_headers) {
            let manager = DeviceMotionManager()
            manager.datapoints.append(DeviceMotionDatapoint(
                timestamp: 1.0, roll: 0.1, pitch: 0.2, yaw: 0.3,
                rotation_rate_x: 0.4, rotation_rate_y: 0.5, rotation_rate_z: 0.6,
                gravity_x: 0.0, gravity_y: 0.0, gravity_z: -1.0,
                user_accel_x: 0.01, user_accel_y: 0.02, user_accel_z: 0.03,
                magnetic_field_calibration_accuracy: .high,
                magnetic_field_x: 10, magnetic_field_y: 20, magnetic_field_z: 30))
            return manager
        }
    }

    /// BD7: a cached sample already holds wall-clock seconds; `flush()` must not add the manager's (reset) offset again.
    /// The offset is set to a value that would show in the row if flush still added it.
    func testMotionFlushWritesCachedWallTimeWithoutOffset() {
        let makers: [(stream: String, make: () -> DataServiceProtocol)] = [
            ("accel", {
                let manager = AccelerometerManager()
                manager.offset_since_1970 = 5000
                manager.datapoints.append(AccelerometerDataPoint(timestamp: 1_700_000_000.5, accuracy: 0, x: 0.1, y: 0.2, z: 0.3))
                return manager
            }),
            ("gyro", {
                let manager = GyroManager()
                manager.offset_since_1970 = 5000
                manager.datapoints.append(GyroDataPoint(timestamp: 1_700_000_000.5, x: 0.1, y: 0.2, z: 0.3))
                return manager
            }),
            ("magnetometer", {
                let manager = MagnetometerManager()
                manager.offset_since_1970 = 5000
                manager.datapoints.append(MagnetometerDataPoint(timestamp: 1_700_000_000.5, x: 0.1, y: 0.2, z: 0.3))
                return manager
            }),
            ("devicemotion", {
                let manager = DeviceMotionManager()
                manager.offset_since_1970 = 5000
                manager.datapoints.append(DeviceMotionDatapoint(
                    timestamp: 1_700_000_000.5, roll: 0.1, pitch: 0.2, yaw: 0.3,
                    rotation_rate_x: 0.4, rotation_rate_y: 0.5, rotation_rate_z: 0.6,
                    gravity_x: 0.0, gravity_y: 0.0, gravity_z: -1.0,
                    user_accel_x: 0.01, user_accel_y: 0.02, user_accel_z: 0.03,
                    magnetic_field_calibration_accuracy: .high,
                    magnetic_field_x: 10, magnetic_field_y: 20, magnetic_field_z: 30))
                return manager
            }),
        ]
        for (stream, make) in makers {
            UploadStudy.seed()
            make().createNewFile()
            drainQueues()
            guard let name = assertLanded(stream: stream) else { return }
            let lines = csvLines(name)
            XCTAssertEqual(lines.count, 2, "\(stream): header + one row, got \(lines)")
            XCTAssertEqual(lines.last?.split(separator: ",").first.map(String.init), "1700000000500", "\(stream): row time")
        }
    }

    /// `GPSManager.initCollecting` makes the store only when location is allowed (not in the host), so the store is
    /// made with the same `createStore("gps", ...)` call; the row goes through `recordGpsData`, as a location update does.
    func testGpsFileReachesUploadFolder() {
        exercise(stream: "gps", headers: gps_headers) {
            let manager = GPSManager()
            manager.dataStorage = DataStorageManager.sharedInstance.createStore("gps", headers: gps_headers)
            manager.recordGpsData(manager.locationManager, locations: [
                CLLocation(coordinate: CLLocationCoordinate2D(latitude: 42.0, longitude: -71.0), altitude: 10,
                           horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()),
            ])
            return manager
        }
    }

    func testPowerStateFileReachesUploadFolder() {
        exercise(stream: "powerState", headers: power_state_headers) {
            let manager = PowerStateManager()
            manager.didLockUnlock(true)
            return manager
        }
    }

    func testProximityFileReachesUploadFolder() {
        exercise(stream: "proximity", headers: proximity_headers) {
            let manager = ProximityManager()
            manager.proximityStateDidChange(Notification(name: UIDevice.proximityStateDidChangeNotification))
            return manager
        }
    }

    /// The row is stored the way `NetworkAccessMonitor.record_if_changed` stores it: the monitor's state at attach time
    /// is the machine's network, so the test writes the row itself and keeps to the rotate path.
    func testReachabilityFileReachesUploadFolder() {
        exercise(stream: "reachability", headers: reachability_headers) {
            let manager = ReachabilityManager()
            manager.dataStorage.store([String(Int64(Date().timeIntervalSince1970 * 1000)), "wifi"])
            return manager
        }
    }

    func testIosLogFileReachesUploadFolder() {
        for retire in [Retire.createNewFile, .finishCollecting] {
            UploadStudy.seed()
            let manager = AppEventManager.sharedInstance
            XCTAssertTrue(manager.initCollecting())  // makes the store, as every start of the services does
            manager.logAppEvent(event: "p5_test_event", msg: "one row")
            switch retire {
            case .createNewFile: manager.createNewFile()
            case .finishCollecting: manager.finishCollecting()  // also logs "stop_collecting"
            }
            guard let name = assertLanded(stream: "ios_log") else { return }
            XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], "\(retire): other files in uploaddata/")
            XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "\(retire): currentdata/ not empty")
            let lines = csvLines(name)
            XCTAssertEqual(lines.first, app_event_headers.joined(separator: ","), "\(retire): header line")
            XCTAssertTrue(lines.contains { $0.contains("p5_test_event") }, "\(retire): the row is missing: \(lines)")
            if retire == .finishCollecting {
                XCTAssertTrue(lines.contains { $0.contains("stop_collecting") }, "stop row missing: \(lines)")
            }
        }
    }

    // MARK: crash leftovers

    /// A process that died with files open leaves them in currentdata/; the next launch's `moveUnknownJunkToUpload`
    /// moves every .csv / .mp4 / .wav and only logs other names.
    func testCrashLeftoversAreMovedToUploadFolder() throws {
        UploadStudy.seed()
        let open = DataStorageManager.sharedInstance.createStore("accel", headers: accelerometer_headers)
        open.store(["1", "unknown", "0.1", "0.2", "0.3"])  // file open, never retired
        let openName = try XCTUnwrap(UploadFolders.files(UploadFolders.current, stream: "accel").first)
        // the new process has no live stores (BU1: a live store's file is not moved)
        LIVE_STORE_FILES_LOCK.lock(); LIVE_STORE_FILES.removeAll(); LIVE_STORE_FILES_LOCK.unlock()
        let plain = ["p6stress_gyro_1765300000001.csv", "p6stress_voiceRecording_x_1765300000002.mp4",
                     "p6stress_voiceRecording_x_1765300000003.wav"]
        for name in plain {
            XCTAssertTrue(FileManager.default.createFile(atPath: UploadFolders.current.appendingPathComponent(name).path,
                                                         contents: Data("x".utf8)))
        }
        let other = "notes.txt"
        FileManager.default.createFile(atPath: UploadFolders.current.appendingPathComponent(other).path, contents: Data("x".utf8))

        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()

        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), ([openName] + plain).sorted())
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [other], "only the non-upload name stays")
        let lines = csvLines(openName)
        XCTAssertEqual(lines.count, 2, "the open file keeps header + row: \(lines)")
    }
}
