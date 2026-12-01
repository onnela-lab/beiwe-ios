import Foundation

public enum CompletedSurveyAction: Equatable {
    case resetForRetake
    case removeFromActiveSurveys
    case keepAsIs
}

/// What the survey refresh does with an active survey; only the isComplete case acts.
/// Always-available surveys are reset so they can be retaken (else they stay on the "done" page).
/// Trigger-on-first-download surveys are never removed: staying in the list as complete is what stops them from being re-triggered,
/// and only a new push reloads them. Always-available wins when a survey is both.
public func completedSurveyAction(isComplete: Bool, alwaysAvailable: Bool, triggerOnFirstDownload: Bool) -> CompletedSurveyAction {
    guard isComplete else {
        return .keepAsIs
    }
    if alwaysAvailable {
        return .resetForRetake
    }
    if !triggerOnFirstDownload {
        return .removeFromActiveSurveys
    }
    return .keepAsIs
}
