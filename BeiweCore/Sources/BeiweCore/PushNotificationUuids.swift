import Foundation

/// Entries appended to the study's notification-uuid history for one push: the receive time first, then every notification uuid.
/// The history goes to the backend, which only needs the uuids; the time entry is the existing wire format.
/// Dictionary order is unspecified, so uuids of different surveys can come in any order.
public func notificationUuidsToRecord(receivedAt: String, surveyIdsToNotificationUuids: [String: [String]]) -> [String] {
    var entries = [receivedAt]
    for notificationUuids in surveyIdsToNotificationUuids.values {
        entries.append(contentsOf: notificationUuids)
    }
    return entries
}
