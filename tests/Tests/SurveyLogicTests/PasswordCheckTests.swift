import BeiweCore
import XCTest

class PasswordCheckTests: XCTestCase {
    // the normal login: right password, nothing to write
    func testMatchingPasswordLogsInWithoutStoring() {
        AssertEqual(AppDelegateLogic.checkEnteredPassword(entered: "pw", stored: "pw"), PasswordCheckResult(passwordToStore: nil, passwordMatches: true))
    }

    // a wrong password must never be stored or accepted when one exists
    func testWrongPasswordIsRejectedWithoutStoring() {
        AssertEqual(AppDelegateLogic.checkEnteredPassword(entered: "nope", stored: "pw"), PasswordCheckResult(passwordToStore: nil, passwordMatches: false))
    }

    // the lost-keychain repair: with nothing stored the entered password is adopted and accepted
    func testEmptyStoredPasswordAdoptsTheEnteredOne() {
        AssertEqual(AppDelegateLogic.checkEnteredPassword(entered: "pw", stored: ""), PasswordCheckResult(passwordToStore: "pw", passwordMatches: true))
    }

    // comparison is exact, so case and whitespace differences are a mismatch
    func testComparisonIsCaseAndWhitespaceSensitive() {
        AssertFalse(AppDelegateLogic.checkEnteredPassword(entered: "PW", stored: "pw").passwordMatches)
        AssertFalse(AppDelegateLogic.checkEnteredPassword(entered: "pw ", stored: "pw").passwordMatches)
    }
}
