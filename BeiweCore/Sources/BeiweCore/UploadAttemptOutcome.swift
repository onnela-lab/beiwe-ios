import Foundation

public enum UploadAttemptOutcome: Equatable {
    /// 2xx: the server has the file, so the caller deletes it. `bodyMessage` is logged as-is.
    case uploaded(bodyMessage: String)
    /// anything else: the file stays and is retried on a later upload run.
    case failed(errorMessage: String)
}

/// Beiwe servers only answer a data upload with a status code, 2xx means stored. Every other case is a failure to retry.
/// The message texts end up in the ios_log "upload error" event, so they are part of the data format.
/// `errorDescription` is the transport error's description (used only when the request itself failed).
public func uploadAttemptOutcome(requestSucceeded: Bool, statusCode: Int?, body: String?, errorDescription: String, filename: String) -> UploadAttemptOutcome {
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
