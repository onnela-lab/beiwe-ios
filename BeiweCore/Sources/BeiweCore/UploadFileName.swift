import Foundation

/// Which files in the data folders get uploaded: the csv data streams plus audio survey recordings (.mp4, .wav).
/// Anything else is left alone and only logged. `dataFileSuffix` is passed in so the app's constant stays the single source.
/// Matching is on the end of the name and case sensitive.
public func isUploadFileName(_ filename: String, dataFileSuffix: String) -> Bool {
    return filename.hasSuffix(dataFileSuffix) || filename.hasSuffix(".mp4") || filename.hasSuffix(".wav")
}
