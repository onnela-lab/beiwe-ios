import XCTest
@testable import Beiwe2

// BU4: after a restart of the data services (settings change: stop_all_services, re-add, start) every service
// waited for the old `nextDataServicesCheck` (up to 10 s ahead) before it started again.
// A fresh TimerManager with a fake service: no sensors, no network. The check function is called by hand with
// chosen times; the real 1.5 s Timer that `start()` creates is stopped in tearDown before it can fire.

private final class FakeService: DataServiceProtocol {
    var starts = 0
    var pauses = 0
    var finishes = 0
    func initCollecting() -> Bool { true }
    func startCollecting() { starts += 1 }
    func pauseCollecting() { pauses += 1 }
    func finishCollecting() { finishes += 1 }
    func createNewFile() {}
    func flush() {}
}

final class TimerRestartTests: XCTestCase {
    private let manager = TimerManager()

    override func tearDown() {
        manager.stop_all_services()  // invalidates the Timer that start() made
        super.tearDown()
    }

    /// The restart a researcher's settings change causes: the first tick after `start()` (1.5 s) must start the service.
    func testServiceStartsOnFirstTickAfterRestart() {
        let before = FakeService()
        manager.addDataService(on_duration: 60, off_duration: 60, dataService: before)
        let t0 = Date()
        manager.checkDataCollectionServicesToggleLogic(t0)
        XCTAssertEqual(before.starts, 1, "service starts on the first check")
        XCTAssertGreaterThan(manager.nextDataServicesCheck, t0, "the check pushes the next check ahead")

        manager.stop_all_services()
        XCTAssertEqual(before.finishes, 1)
        let after = FakeService()
        manager.addDataService(on_duration: 60, off_duration: 60, dataService: after)
        manager.start()

        manager.checkDataCollectionServicesToggleLogic(t0.addingTimeInterval(1.5))
        XCTAssertEqual(after.starts, 1, "restarted service must start on the 1.5 s tick, not wait for the old check time")
        XCTAssertEqual(before.starts, 1, "the old service is gone and untouched")
    }

    /// First launch is unchanged: the initial value is epoch 0 and the first check starts the service.
    func testFreshManagerStartsServiceOnFirstCheck() {
        XCTAssertEqual(manager.nextDataServicesCheck, Date(timeIntervalSince1970: 0))
        let service = FakeService()
        manager.addDataService(on_duration: 60, off_duration: 60, dataService: service)
        manager.start()
        XCTAssertEqual(manager.nextDataServicesCheck, Date(timeIntervalSince1970: 0), "start() on a fresh manager changes nothing")
        manager.checkDataCollectionServicesToggleLogic(Date().addingTimeInterval(1.5))
        XCTAssertEqual(service.starts, 1)
    }
}
