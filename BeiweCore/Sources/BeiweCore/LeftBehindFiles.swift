import Foundation

/// entries are absolute paths, the listing is relative names, so compare last path components
public func leftBehindFilesToMove(entries: [String], directoryListing: [String]) -> [String] {
    let names = Set(entries.map { ($0 as NSString).lastPathComponent })
    return directoryListing.filter { names.contains(($0 as NSString).lastPathComponent) }
}

/// entries whose file is still in the directory, ie the move failed
public func leftBehindEntriesToKeep(entries: [String], directoryListing: [String]) -> [String] {
    let present = Set(directoryListing.map { ($0 as NSString).lastPathComponent })
    return entries.filter { present.contains(($0 as NSString).lastPathComponent) }
}
