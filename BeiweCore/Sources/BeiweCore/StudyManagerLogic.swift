import Foundation

public enum CompletedSurveyAction: Equatable {
    case resetForRetake
    case removeFromActiveSurveys
    case keepAsIs
}

/// BS6: what a push event does to the survey it names.
public enum SurveyEventOutcome: Equatable {
    /// SR1: the survey is open on screen; keep the stored object (answers stay) and only update its ids and `received`.
    case keepAndRetag
    /// SR2, SR6, CR2: swap in a fresh object (saved state cleared; a submitted survey is listed again).
    case replaceFresh
    /// SR5: every id was applied before, nothing to do.
    case ignore
}

/// BS6 part 2: what a downloaded survey definition does to the stored active survey.
public enum ChangedSurveyAction: Equatable {
    /// the stored snapshot equals the download
    case leave
    /// CR3: only timings, name or settings changed (or a finished trigger-only survey): store the new snapshot, keep answers and state
    case updateSnapshot
    /// SR3, CR3: the question list changed: swap in a fresh object (saved state cleared)
    case replaceFresh
}

/// A message the participant must see once, after a survey was force-closed under them (SR3, CR4).
public enum SurveyNotice: String, Equatable {
    case contentChanged
    case removed

    /// Localizable.xcstrings key of the dialog text
    public var messageKey: String {
        switch self {
        case .contentChanged: return "survey_content_changed_restart"
        case .removed: return "survey_removed_by_study"
        }
    }
}

public enum UploadAttemptOutcome: Equatable {
    /// 2xx: the server has the file, so the caller deletes it. `bodyMessage` is logged as-is.
    case uploaded(bodyMessage: String)
    /// anything else: the file stays and is retried on a later upload run.
    case failed(errorMessage: String)
}

public struct PersistentActionsDue {
    public let checkForSurveys: Bool
    /// Due by time only, whatever the network says.
    public let uploadIsDue: Bool
    /// Due and the network allows it: the pass starts.
    public let uploadNow: Bool
    /// The next-upload time and the save move only with a started pass; a pass skipped for the network stays due,
    /// so the next timer tick and a network change retry it.
    public let advanceUploadSchedule: Bool
    public let updateDeviceSettings: Bool
}

/// The survey settings that decide which questions are drawn and in what order (part of a survey's content).
public struct SurveyContentSettings: Equatable {
    public let randomize: Bool
    public let numberOfRandomQuestions: Int?
    public let randomizeWithMemory: Bool

    public init(randomize: Bool, numberOfRandomQuestions: Int?, randomizeWithMemory: Bool) {
        self.randomize = randomize
        self.numberOfRandomQuestions = numberOfRandomQuestions
        self.randomizeWithMemory = randomizeWithMemory
    }
}

public enum StudyManagerLogic {
    /// BD23/SR5: the survey ids of a push to activate. A survey whose notification uuids are ALL already applied is
    /// skipped (a repeat does nothing, so a part-answered or submitted survey is left alone). A survey with no uuid
    /// information (old push format, missing or empty entry) is always new (SR2-Q3 A). Order of `surveyIds` is kept.
    public static func surveyIdsToActivate(surveyIds: [String], notificationUuids: [String: [String]]?, applied: [String: [String]]?) -> [String] {
        return surveyIds.filter { surveyId in
            guard let uuids = notificationUuids?[surveyId], !uuids.isEmpty else { return true }
            let appliedForSurvey = Set(applied?[surveyId] ?? [])
            return !uuids.allSatisfy { appliedForSurvey.contains($0) }
        }
    }

    /// BS6: decision for one survey named by a push. `existing` = an ActiveSurvey is stored for it, `isOpen` = it is open
    /// on screen now (the presenter holds that object), `eventIds` = the push's uuids for it, `appliedIds` = the ids
    /// applied before. An event without ids is never ignored (SR2-Q3 A). `isSubmitted` is accepted so the submitted case
    /// (CR2: fresh and listed again) stays explicit; it never changes the outcome, a submitted survey cannot be open.
    public static func surveyEventOutcome(existing: Bool, isOpen: Bool, isSubmitted: Bool, eventIds: [String], appliedIds: [String] = []) -> SurveyEventOutcome {
        if !eventIds.isEmpty && eventIds.allSatisfy({ appliedIds.contains($0) }) { return .ignore }
        if existing && isOpen && !isSubmitted { return .keepAndRetag }
        return .replaceFresh
    }

    /// SR3-Q1 A, widened by Eli 2026-12-10 (BS5). Content changed = the question list changed (id, text, type, answer
    /// choices, min/max, text field type, display logic, required; order counts) OR `randomize`, `numberOfRandomQuestions`
    /// or `randomizeWithMemory` changed (they decide the random draw, which an open survey keeps). Timings, name,
    /// always-available, trigger, survey type and the audio settings are not content. Generic so the caller passes its
    /// question models; `Q`'s `==` decides what a question change is.
    public static func surveyContentChanged<Q: Equatable>(old: [Q], new: [Q], oldSettings: SurveyContentSettings, newSettings: SurveyContentSettings) -> Bool {
        return old != new || oldSettings != newSettings
    }

    /// CR3: what to do with the stored survey for a downloaded one. `isCompletedTrigger` (BS4): a finished trigger-only
    /// survey is never reset by a download, only a push reloads it.
    public static func changedSurveyAction(definitionChanged: Bool, contentChanged: Bool, isCompletedTrigger: Bool) -> ChangedSurveyAction {
        guard definitionChanged else { return .leave }
        if isCompletedTrigger { return .updateSnapshot }
        return contentChanged ? .replaceFresh : .updateSnapshot
    }

    /// SR3: the open survey is force-closed when its object was replaced by a content change. A submitted survey has
    /// nothing left to restart; a survey that is not open has nothing on screen (CR3).
    public static func forceCloseNeeded(action: ChangedSurveyAction, isOpen: Bool, isSubmitted: Bool) -> Bool {
        return action == .replaceFresh && isOpen && !isSubmitted
    }

    /// Dialog queue: one dialog per message, however many surveys caused it.
    public static func enqueueNotice(_ queue: [SurveyNotice], _ notice: SurveyNotice) -> [SurveyNotice] {
        return queue.contains(notice) ? queue : queue + [notice]
    }

    /// SR3-Q7: button order inside a section, newest change first, then by `key` (name, or id for unnamed surveys).
    public static func surveyListedBefore(changedAt: Double, key: String, otherChangedAt: Double, otherKey: String) -> Bool {
        if changedAt != otherChangedAt { return changedAt > otherChangedAt }
        return key < otherKey
    }

    /// The applied record after `surveyId` was activated with `uuids`: unseen uuids appended, nothing ever removed (SR5-Q3 C).
    public static func recordApplied(_ applied: [String: [String]]?, surveyId: String, uuids: [String]) -> [String: [String]] {
        var record = applied ?? [:]
        if uuids.isEmpty { return record }
        var known = record[surveyId] ?? []
        for uuid in uuids where !known.contains(uuid) { known.append(uuid) }
        record[surveyId] = known
        return record
    }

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
    /// A stored time more than one interval ahead is also due (clock was moved back, or the interval was shortened).
    public static func persistentActionsDue(
        now: Int64,
        nextSurveyCheck: Int64?,
        nextUploadCheck: Int64?,
        nextDeviceSettingsCheck: Int64?,
        surveyIntervalSeconds: Int64,
        uploadIntervalSeconds: Int64,
        deviceSettingsIntervalSeconds: Int64,
        uploadOverCellular: Bool,
        networkState: NetworkState
    ) -> PersistentActionsDue {
        func isDue(_ next: Int64?, _ interval: Int64) -> Bool {
            let next = next ?? 0
            return now > next || TGuard.nextTimeIsFarFuture(now: now, next: next, interval: interval)
        }
        let uploadIsDue = isDue(nextUploadCheck, uploadIntervalSeconds)
        let uploadNow = uploadIsDue && uploadNetworkAllowed(state: networkState, uploadOverCellular: uploadOverCellular)
        return PersistentActionsDue(
            checkForSurveys: isDue(nextSurveyCheck, surveyIntervalSeconds),
            uploadIsDue: uploadIsDue,
            uploadNow: uploadNow,
            advanceUploadSchedule: uploadNow,
            updateDeviceSettings: isDue(nextDeviceSettingsCheck, deviceSettingsIntervalSeconds)
        )
    }

    /// BDU2: a scene connects within this many seconds of didFinishLaunching only when the user opened the app (the
    /// UI comes up at once); a background-launched process (BGTask, silent push, location) gets its scene later.
    public static let launchForegroundWindowSeconds: Double = 5

    public static func launchedInBackground(secondsSinceLaunch: Double) -> Bool {
        return secondsSinceLaunch > launchForegroundWindowSeconds
    }

    /// BDU1/BDU2: the first study load in a process that was launched from a dead state into the foreground (the
    /// user opened the app) makes the upload due, so files that wait do not sit out a stored time up to one
    /// frequency ahead. A launch into the background state (BGTask, silent push, location: `launchedInBackground`)
    /// keeps the stored time. A past or missing time is kept, later loads in the same process (`launchPassDone`)
    /// change nothing. The normal check (network, cellular setting) and the periodic schedule still apply to the
    /// pass this triggers.
    public static func uploadCheckForLaunch(stored: Int64?, now: Int64, launchPassDone: Bool,
                                            launchedInBackground: Bool) -> Int64? {
        guard !launchPassDone, !launchedInBackground, let stored = stored else { return stored }
        return min(stored, now - 1)
    }

    /// Study setting `allow_upload_over_cellular_data` decides for cellular (a hotspot over Wi-Fi counts as cellular);
    /// real Wi-Fi always uploads; offline never does. Used by the timed pass and the chained pass after an upload.
    public static func uploadNetworkAllowed(state: NetworkState, uploadOverCellular: Bool) -> Bool {
        switch state {
        case .wifi: return true
        case .cellular: return uploadOverCellular
        case .unreachable: return false
        }
    }

    /// Persisted "next check" time: whole epoch seconds, `now` truncated, then the interval added.
    /// It counts from now (not from the old value), so a late check pushes every later one back.
    public static func nextPersistentCheckTime(now: Date, intervalSeconds: Int64) -> Int64 {
        return Int64(now.timeIntervalSince1970) + intervalSeconds
    }

    /// Beiwe servers only answer a data upload with a status code, 2xx means stored. Every other case is a failure to retry.
    /// The message texts end up in the ios_log "upload error" event, so they are part of the data format.
    /// `errorDescription` is the transport error's description (used only when the request itself failed).
    public static func uploadAttemptOutcome(requestSucceeded: Bool, statusCode: Int?, body: String?, errorDescription: String, filename: String) -> UploadAttemptOutcome {
        guard requestSucceeded else {
            return .failed(errorMessage: "upload ERROR: \(errorDescription) for file \(filename)")
        }
        guard let statusCode = statusCode else {
            return .failed(errorMessage: "upload failed - not a status code or other .failure case? for file \(filename)")
        }
        var bodyMessage = body ?? "(no message)"
        if bodyMessage == "" { bodyMessage = "(no message)" }
        if statusCode >= 200 && statusCode < 300 {
            return .uploaded(bodyMessage: bodyMessage)
        }
        return .failed(errorMessage: "bad statuscode: \(statusCode) for file \(filename) with message '\(bodyMessage)'")
    }
}
