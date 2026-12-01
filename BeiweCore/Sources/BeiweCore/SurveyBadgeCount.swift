import Foundation

/// App icon badge: surveys still waiting for the participant. Always-available surveys never count, they are never "due".
public func unfinishedSurveyBadgeCount(_ surveys: [(isComplete: Bool, alwaysAvailable: Bool)]) -> Int {
    return surveys.filter { !$0.isComplete && !$0.alwaysAvailable }.count
}
