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
    /// Debug2 seed file: only a server host under the reserved `.invalid` TLD (never resolves) may be seeded, so a
    /// typo or a copied real study can never make the dev build upload sensor data to a real server.
    /// Compares the parsed host, so `https://real.example/x.invalid` and `https://a.invalid@real.example` are refused.
    public static func isFakeStudyHost(customApiUrl: String?) -> Bool {
        guard let urlString = customApiUrl, let host = URL(string: urlString)?.host?.lowercased() else {
            return false
        }
        return host.hasSuffix(".invalid")
    }

    /// Login check. An empty stored password means the keychain lost it (probably a build credential change), so the entered one is adopted
    /// and accepted instead of locking the participant out of their study.
    public static func checkEnteredPassword(entered: String, stored: String) -> PasswordCheckResult {
        if stored.isEmpty {
            return PasswordCheckResult(passwordToStore: entered, passwordMatches: true)
        }
        return PasswordCheckResult(passwordToStore: nil, passwordMatches: entered == stored)
    }

    /// Text sent to the server as `last_app_start`: "y-MM-dd HH:mm:ss <zone id>", the same text `currentTimestamp` gives.
    /// Device locale on purpose, as `dateFormat()` in Common.swift does, so the uploaded text keeps its old form.
    public static func startTimeText(_ start: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "y-MM-dd HH:mm:ss"
        return formatter.string(from: start) + " " + timeZone.identifier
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
        return isoTimeIntervalOrNil(timeString: timeString) ?? 0
    }

    /// The parse behind `isoStringToTimeInterval`; nil when no format fits.
    static func isoTimeIntervalOrNil(timeString: String) -> TimeInterval? {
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
        return nil
    }

    /// Delivered notifications come back in no documented order, so the backlog is handled oldest `sent_time` first.
    /// A missing or unparsable time (not 0, which would sort first) goes after the dated ones; equal times and the
    /// undated keep arrival order. One time per push (the earliest of its events), so this is push order, not per survey.
    public static func sortedBySentTime<T>(_ items: [T], sentTime: (T) -> String?) -> [T] {
        let keyed = items.enumerated().map { (index: $0.offset, item: $0.element, time: parsedTime(sentTime($0.element))) }
        return keyed.sorted { a, b in
            switch (a.time, b.time) {
            case let (x?, y?): return x != y ? x < y : a.index < b.index
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.index < b.index
            }
        }.map { $0.item }
    }

    private static func parsedTime(_ timeString: String?) -> TimeInterval? {
        guard let timeString = timeString, !timeString.isEmpty else { return nil }
        return isoTimeIntervalOrNil(timeString: timeString)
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
