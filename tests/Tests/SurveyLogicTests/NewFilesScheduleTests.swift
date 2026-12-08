import BeiweCore
import XCTest

private let scheduled = Date(timeIntervalSince1970: 1_000)

class NewFilesScheduleTests: XCTestCase {
    // before the scheduled time nothing rotates
    func testBeforeScheduledTimeIsNotDue() {
        AssertNil(TimerManagerLogic.nextNewFilesTimeIfDue(now: Date(timeIntervalSince1970: 999), scheduledAt: scheduled, intervalSeconds: 900))
    }

    // pinned: the comparison is strict, a tick exactly on the scheduled time does not rotate
    func testExactlyOnScheduledTimeIsNotDue() {
        AssertNil(TimerManagerLogic.nextNewFilesTimeIfDue(now: scheduled, scheduledAt: scheduled, intervalSeconds: 900))
    }

    // the next rotation counts from the tick that did the work, not from the old schedule
    func testDueRotationSchedulesTheNextOneFromNow() {
        let next = TimerManagerLogic.nextNewFilesTimeIfDue(now: Date(timeIntervalSince1970: 1_005), scheduledAt: scheduled, intervalSeconds: 900)
        AssertEqual(next, Date(timeIntervalSince1970: 1_905))
    }

    // the very first tick runs against the epoch default, so the first rotation happens immediately
    func testEpochDefaultScheduleIsDueOnTheFirstTick() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        AssertEqual(TimerManagerLogic.nextNewFilesTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 0), intervalSeconds: 60),
                    Date(timeIntervalSince1970: 1_700_000_060))
    }

    // BD28: clock moved back, a schedule far beyond one interval must rotate now instead of waiting out the jump
    func testScheduleFarBeyondOneIntervalIsDue() {
        let now = Date(timeIntervalSince1970: 1_000)
        let next = TimerManagerLogic.nextNewFilesTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_000 + 901), intervalSeconds: 900)
        AssertEqual(next, Date(timeIntervalSince1970: 1_900))
    }

    // BD28 boundary: a normal run stores exactly now + interval, that must keep waiting (clock sane, unchanged)
    func testScheduleExactlyOneIntervalAheadIsNotDue() {
        let now = Date(timeIntervalSince1970: 1_000)
        AssertNil(TimerManagerLogic.nextNewFilesTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_900), intervalSeconds: 900))
    }

    // BD28: a year-ahead schedule (clock set forward, then corrected) is the CR8 case
    func testScheduleAYearAheadIsDue() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let next = TimerManagerLogic.nextNewFilesTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_700_000_000 + 365 * 86_400), intervalSeconds: 900)
        AssertEqual(next, Date(timeIntervalSince1970: 1_700_000_900))
    }
}
