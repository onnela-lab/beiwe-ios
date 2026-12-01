import Foundation

/// Log-friendly file path: drops the per-install container prefix and everything up to "Library/", so logs show e.g. "currentdata/x.csv".
/// With more than one "Library/" in the path only the part between the first two is kept (the rest is cut), which is fine for log text.
public func shortenedLogPath(_ path: String) -> String {
    let withoutContainer = path.replacingOccurrences(of: "/var/mobile/Containers/Data/Application/", with: "")
    if withoutContainer.contains("Library/") {
        return withoutContainer.components(separatedBy: "Library/")[1].description
    }
    return withoutContainer
}
