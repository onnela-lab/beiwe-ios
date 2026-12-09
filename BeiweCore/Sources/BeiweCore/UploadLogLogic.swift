import Foundation

public enum UploadLogLogic {
    public struct Row: Equatable {
        public let event: String
        public let msg: String
        public let d1: String
    }

    /// The one "upload error" ios_log row of a pass. nil when nothing failed. d1 = first failed file.
    public static func errorRow(failedCount: Int, firstError: String, firstFile: String) -> Row? {
        if failedCount <= 0 { return nil }
        let files = failedCount == 1 ? "1 file" : "\(failedCount) files"
        return Row(event: "upload error", msg: "upload errors: \(files) failed; first: \(firstError)", d1: firstFile)
    }
}

/// Collects the failures of an upload pass so the pass writes one row. Uploads are async: the dispatch
/// loop ends before the completions, so the row is written by whichever comes last (loop end or the last
/// completion). `inFlight` is the caller's slot count, read after the completion released its slot.
/// A flush takes and resets the tally, so a double flush attempt writes nothing the second time.
public final class UploadErrorTally {
    private let lock = NSLock()
    private var loops = 0
    private var failedCount = 0
    private var firstError = ""
    private var firstFile = ""

    public init() {}

    public func beginPass() {
        lock.lock()
        loops += 1
        lock.unlock()
    }

    public func recordFailure(message: String, filename: String) {
        lock.lock()
        if failedCount == 0 {
            firstError = message
            firstFile = filename
        }
        failedCount += 1
        lock.unlock()
    }

    /// Dispatch loop finished. A row when no file is left in flight.
    public func endPass(inFlight: Int) -> UploadLogLogic.Row? {
        lock.lock()
        defer { lock.unlock() }
        loops = max(0, loops - 1)
        return flushIfIdle(inFlight: inFlight)
    }

    /// A file completed (after its slot was released). A row when it was the last one and no loop runs.
    public func completed(inFlight: Int) -> UploadLogLogic.Row? {
        lock.lock()
        defer { lock.unlock() }
        return flushIfIdle(inFlight: inFlight)
    }

    private func flushIfIdle(inFlight: Int) -> UploadLogLogic.Row? {
        if loops > 0 || inFlight > 0 { return nil }
        let row = UploadLogLogic.errorRow(failedCount: failedCount, firstError: firstError, firstFile: firstFile)
        failedCount = 0
        firstError = ""
        firstFile = ""
        return row
    }
}
