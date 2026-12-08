import Foundation

public enum SurveyLogic {
    /// number_of_random_questions from the server: the backend does not validate it, and a negative value crashed the survey
    /// screen (BS16, loop over `0 ..< n`). Zero already means "show all" like unset (BS18), so every value <= 0 becomes nil.
    public static func normalizedRandomCount(_ n: Int?) -> Int? {
        guard let n = n, n > 0 else { return nil }
        return n
    }
}
