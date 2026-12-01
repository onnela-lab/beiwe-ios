import Foundation

/// Active survey ids whose survey no longer exists in the database (deleted server side), to drop from the active list.
/// Returned in `activeSurveyIds` order so the caller removes them deterministically.
public func deletedActiveSurveyIds(activeSurveyIds: [String], existingSurveyIds: [String]) -> [String] {
    let existing = Set(existingSurveyIds)
    return activeSurveyIds.filter { !existing.contains($0) }
}
