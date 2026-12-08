import BeiweCore
import XCTest

private let entered = Date(timeIntervalSince1970: 1_700_000_000)

class AutoLogoutTests: XCTestCase {
    // back inside the auto-logout window the participant stays logged in
    func testReturnInsideWindowStaysLoggedIn() {
        AssertFalse(AppDelegateLogic.autoLogoutDue(enteredBackground: entered, now: entered.addingTimeInterval(299), seconds: 300))
    }

    // pinned: the comparison is strict, returning exactly at the limit does not log out
    func testReturnExactlyAtLimitStaysLoggedIn() {
        AssertFalse(AppDelegateLogic.autoLogoutDue(enteredBackground: entered, now: entered.addingTimeInterval(300), seconds: 300))
    }

    // the lock must engage once the window has passed
    func testReturnAfterWindowLogsOut() {
        AssertTrue(AppDelegateLogic.autoLogoutDue(enteredBackground: entered, now: entered.addingTimeInterval(301), seconds: 300))
    }

    // BD35: setting the clock back while backgrounded must not defeat the lock
    func testClockSetBackLogsOut() {
        AssertTrue(AppDelegateLogic.autoLogoutDue(enteredBackground: entered, now: entered.addingTimeInterval(-3_600), seconds: 300))
    }

    // BD35 boundary: a clock that stood still (same instant) is a normal quick return
    func testSameInstantStaysLoggedIn() {
        AssertFalse(AppDelegateLogic.autoLogoutDue(enteredBackground: entered, now: entered, seconds: 300))
    }
}
