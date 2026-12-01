import Foundation

/// The push payload's "survey_ids" value is a JSON list of strings. Throws on anything else; the app crashes on that on purpose,
/// malformed data at this key means something is very wrong server side.
public func surveyIdsFromPushJson(_ json: String) throws -> [String] {
    return try JSONDecoder().decode([String].self, from: Data(json.utf8))
}
