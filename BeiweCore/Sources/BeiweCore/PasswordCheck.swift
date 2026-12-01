import Foundation

/// `passwordToStore` is set only when no password was stored; the caller writes it and then compares against what it reads back.
public struct PasswordCheckResult: Equatable {
    public let passwordToStore: String?
    public let passwordMatches: Bool

    // public so tests can build the expected value
    public init(passwordToStore: String?, passwordMatches: Bool) {
        self.passwordToStore = passwordToStore
        self.passwordMatches = passwordMatches
    }
}

/// Login check. An empty stored password means the keychain lost it (probably a build credential change), so the entered one is adopted
/// and accepted instead of locking the participant out of their study.
public func checkEnteredPassword(entered: String, stored: String) -> PasswordCheckResult {
    if stored.isEmpty {
        return PasswordCheckResult(passwordToStore: entered, passwordMatches: true)
    }
    return PasswordCheckResult(passwordToStore: nil, passwordMatches: entered == stored)
}
