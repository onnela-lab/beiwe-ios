import BeiweCore
import XCTest

class PushNotificationUuidsTests: XCTestCase {
    // the receive time entry always leads, even for a push with no uuids
    func testNoUuidsRecordsOnlyTheReceiveTime() {
        AssertEqual(AppDelegateLogic.notificationUuidsToRecord(receivedAt: "T", surveyIdsToNotificationUuids: [:]), ["T"])
    }

    // one survey with several notifications keeps its uuid order after the time entry
    func testOneSurveyKeepsItsUuidOrder() {
        AssertEqual(AppDelegateLogic.notificationUuidsToRecord(receivedAt: "T", surveyIdsToNotificationUuids: ["s1": ["u2", "u1"]]), ["T", "u2", "u1"])
    }

    // every survey's uuids are recorded; across surveys the order is dictionary order, so compare as a set
    func testAllSurveysUuidsAreRecordedAfterTheTime() {
        let entries = AppDelegateLogic.notificationUuidsToRecord(receivedAt: "T", surveyIdsToNotificationUuids: ["s1": ["a"], "s2": ["b", "c"]])
        AssertEqual(entries.first, "T")
        AssertEqual(Array(entries.dropFirst()).sorted(), ["a", "b", "c"])
    }

    // the history is an append-only list sent as is, so a repeated uuid must stay repeated
    func testRepeatedUuidsAreKept() {
        AssertEqual(AppDelegateLogic.notificationUuidsToRecord(receivedAt: "T", surveyIdsToNotificationUuids: ["s1": ["a"], "s2": ["a"]]), ["T", "a", "a"])
    }
}
