import BeiweCore
import XCTest

private let scheduled = Date(timeIntervalSince1970: 1_000)

class SurveyAvailabilityScheduleTests: XCTestCase {
    // before the scheduled time the survey availability refresh does not run
    func testBeforeScheduledTimeIsNotDue() {
        AssertNil(TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: Date(timeIntervalSince1970: 999), scheduledAt: scheduled, intervalSeconds: 300))
    }

    // pinned: the comparison is strict, a tick exactly on the scheduled time does not refresh
    func testExactlyOnScheduledTimeIsNotDue() {
        AssertNil(TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: scheduled, scheduledAt: scheduled, intervalSeconds: 300))
    }

    // the next refresh counts from the tick that did the work, not from the old schedule
    func testDueRefreshSchedulesTheNextOneFromNow() {
        let next = TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: Date(timeIntervalSince1970: 1_005), scheduledAt: scheduled, intervalSeconds: 300)
        AssertEqual(next, Date(timeIntervalSince1970: 1_305))
    }

    // the very first tick runs against the epoch default, so the first refresh happens immediately
    func testEpochDefaultScheduleIsDueOnTheFirstTick() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        AssertEqual(TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 0), intervalSeconds: 300),
                    Date(timeIntervalSince1970: 1_700_000_300))
    }

    // BD29 boundary: a normal run stores exactly now + interval, that must keep waiting (clock sane, unchanged)
    func testScheduleExactlyOneIntervalAheadIsNotDue() {
        let now = Date(timeIntervalSince1970: 1_000)
        AssertNil(TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_300), intervalSeconds: 300))
    }

    // BD29: clock moved back, a schedule beyond one interval must refresh now so finished surveys leave the screen
    func testScheduleFarBeyondOneIntervalIsDue() {
        let now = Date(timeIntervalSince1970: 1_000)
        let next = TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_000 + 301), intervalSeconds: 300)
        AssertEqual(next, Date(timeIntervalSince1970: 1_300))
    }

    // BD29: a year-ahead schedule (clock set forward, then corrected) is the CR8 case
    func testScheduleAYearAheadIsDue() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let next = TimerManagerLogic.nextSurveyAvailabilityTimeIfDue(now: now, scheduledAt: Date(timeIntervalSince1970: 1_700_000_000 + 365 * 86_400), intervalSeconds: 300)
        AssertEqual(next, Date(timeIntervalSince1970: 1_700_000_300))
    }
}
