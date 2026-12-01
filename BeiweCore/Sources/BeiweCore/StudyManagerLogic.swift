import Foundation

public enum CompletedSurveyAction: Equatable {
    case resetForRetake
    case removeFromActiveSurveys
    case keepAsIs
}

public struct PersistentActionsDue {
    public let checkForSurveys: Bool
    /// Due and allowed: the next-upload time still moves when an upload is due but blocked by cellular.
    public let uploadIsDue: Bool
    public let uploadNow: Bool
    public let updateDeviceSettings: Bool
}

public enum StudyManagerLogic {
    /// What the survey refresh does with an active survey; only the isComplete case acts.
    /// Always-available surveys are reset so they can be retaken (else they stay on the "done" page).
    /// Trigger-on-first-download surveys are never removed: staying in the list as complete is what stops them from being re-triggered,
    /// and only a new push reloads them. Always-available wins when a survey is both.
    public static func completedSurveyAction(isComplete: Bool, alwaysAvailable: Bool, triggerOnFirstDownload: Bool) -> CompletedSurveyAction {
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

    /// Active survey ids whose survey no longer exists in the database (deleted server side), to drop from the active list.
    /// Returned in `activeSurveyIds` order so the caller removes them deterministically.
    public static func deletedActiveSurveyIds(activeSurveyIds: [String], existingSurveyIds: [String]) -> [String] {
        let existing = Set(existingSurveyIds)
        return activeSurveyIds.filter { !existing.contains($0) }
    }

    /// A finished trigger-on-first-download survey that is not always-available: it stays in the active list, invisible, and must not be
    /// replaced when its content changes, or it would reappear. Only a new push can reload it. A survey that is both trigger and
    /// always-available is treated as a normal one.
    public static func isCompletedTriggerSurvey(isComplete: Bool, alwaysAvailable: Bool, triggerOnFirstDownload: Bool) -> Bool {
        return isComplete && triggerOnFirstDownload && !alwaysAvailable
    }

    /// App icon badge: surveys still waiting for the participant. Always-available surveys never count, they are never "due".
    public static func unfinishedSurveyBadgeCount(_ surveys: [(isComplete: Bool, alwaysAvailable: Bool)]) -> Int {
        return surveys.filter { !$0.isComplete && !$0.alwaysAvailable }.count
    }

    /// Which network actions to run on this timer tick. The check times are persisted (they survive app termination), so a
    /// missing value reads as 0 and runs at once. Times are whole seconds since 1970.
    public static func persistentActionsDue(
        now: Int64,
        nextSurveyCheck: Int64?,
        nextUploadCheck: Int64?,
        nextDeviceSettingsCheck: Int64?,
        uploadOverCellular: Bool,
        onCellular: Bool
    ) -> PersistentActionsDue {
        let uploadIsDue = now > (nextUploadCheck ?? 0)
        return PersistentActionsDue(
            checkForSurveys: now > (nextSurveyCheck ?? 0),
            uploadIsDue: uploadIsDue,
            uploadNow: uploadIsDue && (uploadOverCellular || !onCellular),
            updateDeviceSettings: now > (nextDeviceSettingsCheck ?? 0)
        )
    }

    /// Persisted "next check" time: whole epoch seconds, `now` truncated, then the interval added.
    /// It counts from now (not from the old value), so a late check pushes every later one back.
    public static func nextPersistentCheckTime(now: Date, intervalSeconds: Int64) -> Int64 {
        return Int64(now.timeIntervalSince1970) + intervalSeconds
    }
}
