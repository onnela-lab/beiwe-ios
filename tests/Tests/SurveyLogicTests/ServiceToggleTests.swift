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

    // BD27: clock moved back, a running service whose stored toggle time is far beyond one on duration must pause at once
    func testRunningServiceWithFarFutureToggleTimePausesAtOnce() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000 + 61), now: 1000)
        AssertEqual(step.action, .pause)
        AssertFalse(step.state.currentlyOn)
        AssertEqual(step.state.nextToggleTime, 1600)
    }

    // BD27: same for a paused service, otherwise a clock correction leaves a data gap for as long as the clock jumped
    func testPausedServiceWithFarFutureToggleTimeStartsAtOnce() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: false, next: 1000 + 601), now: 1000)
        AssertEqual(step.action, .start)
        AssertTrue(step.state.currentlyOn)
        AssertEqual(step.state.nextToggleTime, 1060)
    }

    // BD27 boundary: a normal run stores exactly now + duration, that must keep waiting (clock sane, unchanged)
    func testToggleTimeExactlyOneDurationAheadKeepsWaiting() {
        let running = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000 + 60), now: 1000)
        AssertEqual(running.action, .none)
        AssertEqual(running.wantedCheckTime, 1060)
        let paused = TimerManagerLogic.toggleServiceIfDue(service(on: false, next: 1000 + 600), now: 1000)
        AssertEqual(paused.action, .none)
        AssertEqual(paused.wantedCheckTime, 1600)
    }

    // BD27: a toggle time a year ahead (clock set forward, then corrected) is the CR8 case the cap exists for
    func testToggleTimeAYearAheadTogglesAtOnce() {
        let year: TimeInterval = 365 * 86_400
        AssertEqual(TimerManagerLogic.toggleServiceIfDue(service(on: true, next: 1000 + year), now: 1000).action, .pause)
        AssertEqual(TimerManagerLogic.toggleServiceIfDue(service(on: false, next: 1000 + year), now: 1000).action, .start)
    }

    // the cap must not wake a service that never toggles
    func testServiceWithoutToggleTimeStaysSkippedWhateverTheClock() {
        let step = TimerManagerLogic.toggleServiceIfDue(service(on: true, next: nil), now: 1_700_000_000)
        AssertEqual(step.action, .none)
        AssertNil(step.state.nextToggleTime)
    }

    // BD27 loop check: the stored check is at most one tick ahead, further means the clock moved back
    func testDataServicesCheckFarFutureIsDue() {
        let now = Date(timeIntervalSince1970: 1_000)
        AssertTrue(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: Date(timeIntervalSince1970: 1_011), tickSeconds: 10))
        AssertTrue(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: Date(timeIntervalSince1970: 1_000 + 86_400), tickSeconds: 10))
    }

    // loop check with a sane clock: strictly after the stored time is due, the stored time itself or earlier than one tick is not
    func testDataServicesCheckWithSaneClockIsUnchanged() {
        let now = Date(timeIntervalSince1970: 1_000)
        AssertTrue(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: Date(timeIntervalSince1970: 999), tickSeconds: 10))
        AssertFalse(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: now, tickSeconds: 10))
        AssertFalse(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: Date(timeIntervalSince1970: 1_005), tickSeconds: 10))
        AssertFalse(TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: Date(timeIntervalSince1970: 1_010), tickSeconds: 10))
    }
}
