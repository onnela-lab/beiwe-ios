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

public enum AppDelegateLogic {
    /// Login check. An empty stored password means the keychain lost it (probably a build credential change), so the entered one is adopted
    /// and accepted instead of locking the participant out of their study.
    public static func checkEnteredPassword(entered: String, stored: String) -> PasswordCheckResult {
        if stored.isEmpty {
            return PasswordCheckResult(passwordToStore: entered, passwordMatches: true)
        }
        return PasswordCheckResult(passwordToStore: nil, passwordMatches: entered == stored)
    }

    /// Whether the participant is logged out on return to the foreground: the login expired when
    /// `enteredBackground + seconds` is strictly before `now`. A `now` earlier than `enteredBackground` means the clock was
    /// set back while backgrounded (BD35): that counts as expired, so a clock change cannot bypass the lock.
    public static func autoLogoutDue(enteredBackground: Date, now: Date, seconds: Double) -> Bool {
        return now < enteredBackground || enteredBackground.addingTimeInterval(seconds) < now
    }

    /// Converts an ISO-style time string to a TimeInterval (seconds since 1970).
    /// Used in one place where the was a DST gap that could cause a crash.
    /// Forces utc on instances where there is no timezone indicator.
    public static func isoStringToTimeInterval(timeString: String?) -> TimeInterval {
        guard let timeString = timeString else {
            return 0
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX") // reliable, calendar independent parsing
        // Formats with an explicit zone, with and without fractional seconds. XXXXX accepts Z, +HH:MM and +HHMM.
        for format in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: timeString) {
                return date.timeIntervalSince1970
            }
        }
        // No zone designator: the server sends UTC.
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: timeString) {
                return date.timeIntervalSince1970
            }
        }
        return 0
    }

    /// The push payload's "survey_ids" value is a JSON list of strings. Throws on anything else; the app crashes on that on purpose,
    /// malformed data at this key means something is very wrong server side.
    public static func surveyIdsFromPushJson(_ json: String) throws -> [String] {
        return try JSONDecoder().decode([String].self, from: Data(json.utf8))
    }

    /// Entries appended to the study's notification-uuid history for one push: the receive time first, then every notification uuid.
    /// The history goes to the backend, which only needs the uuids; the time entry is the existing wire format.
    /// Dictionary order is unspecified, so uuids of different surveys can come in any order.
    public static func notificationUuidsToRecord(receivedAt: String, surveyIdsToNotificationUuids: [String: [String]]) -> [String] {
        var entries = [receivedAt]
        for notificationUuids in surveyIdsToNotificationUuids.values {
            entries.append(contentsOf: notificationUuids)
        }
        return entries
    }
}
