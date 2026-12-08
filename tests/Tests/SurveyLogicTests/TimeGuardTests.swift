import BeiweCore
import XCTest

private let now: Int64 = 1_700_000_000

class TimeGuardTests: XCTestCase {
    // a stored time inside its interval is a normal schedule and must not be touched (clock sane)
    func testStoredTimeWithinIntervalIsNotFarFuture() {
        AssertFalse(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + 100, interval: 3600))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + 100, interval: 3600), now + 100)
    }

    // a normal run stores exactly now + interval, so that value must keep waiting (strictly greater only)
    func testStoredTimeExactlyOneIntervalAheadIsNotFarFuture() {
        AssertFalse(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + 3600, interval: 3600))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + 3600, interval: 3600), now + 3600)
    }

    // one second past the interval can only come from a clock that moved back (or a shortened setting)
    func testStoredTimeOneSecondOverIntervalIsFarFuture() {
        AssertTrue(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + 3601, interval: 3600))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + 3601, interval: 3600), now + 3600)
    }

    // the CR8 case: clock set a year ahead, then corrected, leaves a stored time a year away
    func testStoredTimeAYearAheadIsCappedToOneInterval() {
        let year: Int64 = 365 * 86_400
        AssertTrue(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + year, interval: 21_600))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + year, interval: 21_600), now + 21_600)
    }

    // a stored time in the past is the ordinary overdue case (clock moved forward), left as is
    func testStoredTimeInThePastIsNotFarFuture() {
        AssertFalse(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now - 5000, interval: 3600))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now - 5000, interval: 3600), now - 5000)
    }

    // a zero interval from the server stores now, so only a later stored time counts as far future
    func testZeroIntervalOnlyFlagsTimesAfterNow() {
        AssertFalse(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now, interval: 0))
        AssertTrue(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + 1, interval: 0))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + 1, interval: 0), now)
    }

    // a negative interval is a bad server value; it behaves like zero, never like a permanent "due"
    func testNegativeIntervalBehavesLikeZero() {
        AssertFalse(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now, interval: -60))
        AssertTrue(TimeGuardLogic.nextTimeIsFarFuture(now: now, next: now + 1, interval: -60))
        AssertEqual(TimeGuardLogic.effectiveNextTime(now: now, next: now + 1, interval: -60), now)
    }

    // Int64.max would overflow the subtraction; it is still far future and must not crash
    func testExtremeStoredTimeDoesNotOverflow() {
        AssertTrue(TimeGuardLogic.nextTimeIsFarFuture(now: -10, next: Int64.max, interval: 3600))
    }
}
