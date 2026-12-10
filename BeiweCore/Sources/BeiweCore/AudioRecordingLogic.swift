import Foundation

public enum AudioRecordingLogic {
    /// Every way the audio survey screen is left or a take ends. Raw value is the `msg` of the partial-save app event
    /// (no commas: ios_log is written unsanitized and read by position).
    public enum Exit: String, CaseIterable {
        case cancelInitial = "cancel_initial"
        case cancelRecording = "cancel_recording"
        case cancelRecorded = "cancel_recorded"
        case cancelPlaying = "cancel_playing"
        case reRecord = "re_record"
        case recorderFailure = "recorder_failure"
        case zeroLength = "zero_length"
        case encodeError = "encode_error"
        case playerInitFailure = "player_init_failure"
        case fail = "fail"
        case saved = "saved"
    }

    public enum Outcome: Equatable {
        /// file goes to the upload folder, marked by the partial-save app event, survey stays listed
        case keepPartial
        /// no usable audio: delete the tmp file if present, upload nothing
        case nothingToKeep
        /// the Save path, unchanged: encrypted, uploaded, survey done
        case saved
    }

    /// App event (stream ios_log) that marks an uploaded recording as partial; the file name and format stay as saved ones.
    public static let partialEventName = "audio_partial_save"

    /// What to do with the take on this exit. Every non-crash recording is kept (GH87) when the file has bytes and some
    /// seconds were recorded; a zero-length take (stopped before the first timer tick) and the initial state have no audio.
    /// `fileSizeBytes` nil = no file. `seconds` is the recorded length, the app passes `currentLength` where `currentTime` can be 0.
    public static func outcome(exit: Exit, fileSizeBytes: Int64?, seconds: Double) -> Outcome {
        switch exit {
        case .saved:
            return .saved
        case .cancelInitial, .zeroLength:
            return .nothingToKeep
        case .cancelRecording, .cancelRecorded, .cancelPlaying, .reRecord, .recorderFailure, .encodeError,
             .playerInitFailure, .fail:
            guard let bytes = fileSizeBytes, bytes > 0, seconds > 0 else { return .nothingToKeep }
            return .keepPartial
        }
    }

    /// Only record + Save marks the audio survey done; leaving the screen any other way, even with a kept partial file, does not.
    public static func marksSurveyDone(exit: Exit) -> Bool {
        return exit == .saved
    }

    /// The survey stays in the active list after every exit except Save (inverse of `marksSurveyDone`, named for the call site).
    public static func surveyStaysListed(exit: Exit) -> Bool {
        return !marksSurveyDone(exit: exit)
    }

    /// True for a recording a dead process left in the temp directory: the recorder's own file (upper case UUID + .mp4/.wav)
    /// or the encrypted-storage temp file of a crash mid-encrypt (`<patientId>_voiceRecording_<surveyId>_<ms>.mp4|.wav`).
    /// Call it only with names listed from the temp directory: a finished copy in the upload folder has the same name pattern.
    /// Case sensitive like `DataStorageManagerLogic.isUploadFileName`; names with a path separator never match.
    public static func isOrphanRecordingName(_ name: String) -> Bool {
        if name.contains("/") { return false }
        let uuidPattern = "\\A[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\\.(mp4|wav)\\z"
        if name.range(of: uuidPattern, options: .regularExpression) != nil { return true }
        return name.contains("_voiceRecording_") && (name.hasSuffix(".mp4") || name.hasSuffix(".wav"))
    }

    /// The names the launch cleanup deletes from a temp directory listing, in listing order.
    /// A finished recording whose move to the upload folder failed waits for a retry (path in the left-behind list): the
    /// cleanup spares it (BU2). The paths compare by last component.
    public static func orphanRecordingNames(inListing listing: [String], waitingForMove: [String] = []) -> [String] {
        let waiting = Set(waitingForMove.map { ($0 as NSString).lastPathComponent })
        return listing.filter { isOrphanRecordingName($0) && !waiting.contains($0) }
    }
}
