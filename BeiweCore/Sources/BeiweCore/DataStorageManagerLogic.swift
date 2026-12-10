import Foundation

public enum DataStorageManagerLogic {
    /// Log-friendly file path: drops the per-install container prefix and everything up to "Library/", so logs show e.g. "currentdata/x.csv".
    /// With more than one "Library/" in the path only the part between the first two is kept (the rest is cut), which is fine for log text.
    public static func shortenedLogPath(_ path: String) -> String {
        let withoutContainer = path.replacingOccurrences(of: "/var/mobile/Containers/Data/Application/", with: "")
        if withoutContainer.contains("Library/") {
            return withoutContainer.components(separatedBy: "Library/")[1].description
        }
        return withoutContainer
    }

    /// Which files in the data folders get uploaded: the csv data streams plus audio survey recordings (.mp4, .wav).
    /// Anything else is left alone and only logged. `dataFileSuffix` is passed in so the app's constant stays the single source.
    /// Matching is on the end of the name and case sensitive.
    public static func isUploadFileName(_ filename: String, dataFileSuffix: String) -> Bool {
        return filename.hasSuffix(dataFileSuffix) || filename.hasSuffix(".mp4") || filename.hasSuffix(".wav")
    }

    /// Files `moveUnknownJunkToUpload` may move: upload names that no live store has open (BU1). A live store keeps
    /// writing to its file and moves it itself when it retires it; at launch no store exists, so crash leftovers all move.
    /// `openFileNames` are last path components; listing entries may carry a folder prefix.
    public static func junkMoveCandidates(listing: [String], openFileNames: Set<String>, dataFileSuffix: String) -> [String] {
        return listing.filter {
            isUploadFileName($0, dataFileSuffix: dataFileSuffix) && !openFileNames.contains(($0 as NSString).lastPathComponent)
        }
    }

    /// Left-behind entries by where the file waits. CSV entries are paths in currentdata/ (or bare names, old callers);
    /// anything else is a finished audio recording still in the temp folder (BU2). Entries are returned unchanged.
    public static func splitLeftBehind(entries: [String], currentDirectoryPath: String) -> (inCurrent: [String], elsewhere: [String]) {
        var inCurrent: [String] = []
        var elsewhere: [String] = []
        for entry in entries {
            let parent = (entry as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == currentDirectoryPath { inCurrent.append(entry) } else { elsewhere.append(entry) }
        }
        return (inCurrent, elsewhere)
    }

    /// entries are absolute paths, the listing is relative names, so compare last path components
    public static func leftBehindFilesToMove(entries: [String], directoryListing: [String]) -> [String] {
        let names = Set(entries.map { ($0 as NSString).lastPathComponent })
        return directoryListing.filter { names.contains(($0 as NSString).lastPathComponent) }
    }

    /// entries whose file is still in the directory, ie the move failed
    public static func leftBehindEntriesToKeep(entries: [String], directoryListing: [String]) -> [String] {
        let present = Set(directoryListing.map { ($0 as NSString).lastPathComponent })
        return entries.filter { present.contains(($0 as NSString).lastPathComponent) }
    }

    /// One row of a data stream. Only streams flagged `sanitize` (survey answers and timings) have their free text made
    /// safe for the backend's naive split on the delimiter; every other stream is written as is.
    public static func csvLine(fields: [String], sanitize: Bool, delimiter: String) -> String {
        guard sanitize else { return fields.joined(separator: delimiter) }
        let sanitizedFields = fields.map { field in
            field.replacingOccurrences(of: ",", with: ";")
                .replacingOccurrences(of: "[\t\n\r]", with: " ", options: .regularExpression)
        }
        return sanitizedFields.joined(separator: delimiter)
    }
}
