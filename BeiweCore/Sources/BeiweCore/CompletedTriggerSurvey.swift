import Foundation

/// A finished trigger-on-first-download survey that is not always-available: it stays in the active list, invisible, and must not be
/// replaced when its content changes, or it would reappear. Only a new push can reload it. A survey that is both trigger and
/// always-available is treated as a normal one.
public func isCompletedTriggerSurvey(isComplete: Bool, alwaysAvailable: Bool, triggerOnFirstDownload: Bool) -> Bool {
    return isComplete && triggerOnFirstDownload && !alwaysAvailable
}
