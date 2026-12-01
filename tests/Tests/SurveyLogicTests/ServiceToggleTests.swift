import BeiweCore
import XCTest

private func service(on: Bool, next: TimeInterval?, onSeconds: Double = 60, offSeconds: Double = 600) -> ServiceToggleState {
    return ServiceToggleState(currentlyOn: on, nextToggleTime: next, onDurationSeconds: onSeconds, offDurationSeconds: offSeconds)
}

class ServiceToggleTests: XCTestCase {
    // a service that is on and due must pause and sleep for its off duration
    func testDueRunningServicePausesForTheOffDuration() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000), now: 1000)
        AssertEqual(step.action, .pause)
        AssertFalse(step.state.currentlyOn)
        AssertEqual(step.state.nextToggleTime, 1600)
        AssertEqual(step.wantedCheckTime, 1600)
    }

    // a service that is off and due must start and run for its on duration
    func testDuePausedServiceStartsForTheOnDuration() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: false, next: 1000), now: 1000)
        AssertEqual(step.action, .start)
        AssertTrue(step.state.currentlyOn)
        AssertEqual(step.state.nextToggleTime, 1060)
    }

    // streams with no off time (always on) must never be scheduled to pause, and must not pull the next check closer
    func testServiceWithNoOffDurationRunsForever() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: false, next: 1000, offSeconds: 0), now: 1000)
        AssertEqual(step.action, .start)
        AssertNil(step.state.nextToggleTime)
        AssertEqual(step.wantedCheckTime, Double.greatestFiniteMagnitude)
    }

    // BD12 pinned: the next toggle counts from the tick that noticed it, so a late tick shifts the whole schedule
    func testLateTickShiftsTheNextToggle() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000), now: 1007)
        AssertEqual(step.state.nextToggleTime, 1607)
    }

    // before the toggle time nothing may change, but the service reports when it wants the next check
    func testNotDueServiceIsLeftAlone() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000), now: 999)
        AssertEqual(step.action, .none)
        AssertTrue(step.state.currentlyOn)
        AssertEqual(step.state.nextToggleTime, 1000)
        AssertEqual(step.wantedCheckTime, 1000)
    }

    // a service that already runs forever has no toggle time and wants no check
    func testServiceWithoutToggleTimeIsSkipped() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: nil), now: 5000)
        AssertEqual(step.action, .none)
        AssertNil(step.wantedCheckTime)
    }
}
