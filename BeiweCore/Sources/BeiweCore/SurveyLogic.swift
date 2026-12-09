import Foundation

public enum SurveyLogic {
    /// number_of_random_questions from the server: the backend does not validate it, and a negative value crashed the survey
    /// screen (BS16, loop over `0 ..< n`). Zero already means "show all" like unset (BS18), so every value <= 0 becomes nil.
    public static func normalizedRandomCount(_ n: Int?) -> Int? {
        guard let n = n, n > 0 else { return nil }
        return n
    }

    /// Answer cell of the "notification ids" timings row (BS28). `stored` is ActiveSurvey.mostRecentNotificationUUIDs, a
    /// comma joined string. Ids are joined with ";" (explicit; the timings file would turn "," into ";" anyway, but the
    /// delimiter must not depend on that). nil = no usable id, write no row.
    public static func notificationIdsRowAnswer(stored: String?) -> String? {
        let ids = (stored ?? "").split(separator: ",", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return ids.isEmpty ? nil : ids.joined(separator: ";")
    }
}
