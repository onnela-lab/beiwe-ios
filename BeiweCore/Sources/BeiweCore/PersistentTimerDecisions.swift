import Foundation

public struct PersistentActionsDue {
    public let checkForSurveys: Bool
    /// Due and allowed: the next-upload time still moves when an upload is due but blocked by cellular.
    public let uploadIsDue: Bool
    public let uploadNow: Bool
    public let updateDeviceSettings: Bool
}

/// Which network actions to run on this timer tick. The check times are persisted (they survive app termination), so a
/// missing value reads as 0 and runs at once. Times are whole seconds since 1970.
public func persistentActionsDue(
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
