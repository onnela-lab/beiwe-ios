import Foundation

/// mBS41: locks in CURRENT behavior of three candidate bugs (BS41-C1, C4, C13). Fix waits on Eli review.
public enum RegistrationLogic {
    /// BS41-C1: credentials ApiManager holds once a register attempt starts. Today they are the typed
    /// values whatever the outcome; no rollback on failure.
    public static func apiCredentials(previous: (patientId: String, customApiUrl: String?),
                                      typed: (patientId: String, customApiUrl: String?),
                                      succeeded: Bool) -> (patientId: String, customApiUrl: String?) {
        return typed
    }
}

public enum FcmRetryLogic {
    /// BS41-C4: seconds until the next send after a failed one; nil when the send worked.
    /// Every failed send gets its own timer, so chains are never merged.
    public static func retryDelay(errorString: String, period: TimeInterval) -> TimeInterval? {
        return errorString.isEmpty ? nil : period
    }

    /// BS41-C4: retry chains alive after `failedSends` failing sends (each retry is itself a send that fails again).
    public static func liveChains(afterFailedSends failedSends: Int) -> Int {
        return failedSends
    }
}

public enum NetworkObserverLogic {
    /// BS41-C13: observers registered after `calls` calls of startStudyDataServices (no dedupe, no removal until leaveStudy).
    public static func observers(afterStartCalls calls: Int) -> Int {
        return calls
    }
}
