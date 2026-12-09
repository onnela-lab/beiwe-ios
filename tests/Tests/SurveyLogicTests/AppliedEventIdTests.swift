import BeiweCore
import XCTest

/// BD23 part 1: a survey event (notification uuid) already applied is not applied again, so a repeated push does
/// not reset a part-answered survey and a resend after submission does not re-offer it. SR5, SR2-Q3 A, SR5-Q3 C.
class AppliedEventIdTests: XCTestCase {
    private func toActivate(_ ids: [String], _ uuids: [String: [String]]?, _ applied: [String: [String]]?) -> [String] {
        StudyManagerLogic.surveyIdsToActivate(surveyIds: ids, notificationUuids: uuids, applied: applied)
    }

    func testRepeatedPushWithAllUuidsAppliedIsSkipped() {
        AssertEqual(toActivate(["s1"], ["s1": ["a", "b"]], ["s1": ["a", "b"]]), [])
    }

    // applied uuids are a superset of the push's: still skipped
    func testAppliedSupersetIsSkipped() {
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], ["s1": ["a", "b", "c"]]), [])
    }

    func testFirstPushIsNew() {
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], nil), ["s1"])
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], [:]), ["s1"])
    }

    // a push with one new uuid among applied ones is new
    func testPartialUuidOverlapWithinOneSurveyIsNew() {
        AssertEqual(toActivate(["s1"], ["s1": ["a", "b"]], ["s1": ["a"]]), ["s1"])
    }

    // the record is per survey: the same uuid applied to another survey does not count
    func testAppliedUuidOfAnotherSurveyDoesNotCount() {
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], ["s2": ["a"]]), ["s1"])
    }

    // one push, two surveys: only the survey with all uuids applied is skipped, order kept
    func testMixedSurveysSkipOnlyTheAppliedOne() {
        AssertEqual(toActivate(["s1", "s2", "s3"], ["s1": ["a"], "s2": ["b"], "s3": ["c"]], ["s1": ["a"], "s3": ["x"]]), ["s2", "s3"])
    }

    // SR2-Q3 A: no uuid information counts as new, every time
    func testPushWithoutUuidsIsAlwaysNew() {
        AssertEqual(toActivate(["s1"], nil, ["s1": ["a"]]), ["s1"])
        AssertEqual(toActivate(["s1"], [:], ["s1": ["a"]]), ["s1"])
        AssertEqual(toActivate(["s1"], ["s1": []], ["s1": ["a"]]), ["s1"])
    }

    // a survey with no entry in the uuid dict counts as new even when another survey has one
    func testSurveyMissingFromUuidDictIsNew() {
        AssertEqual(toActivate(["s1", "s2"], ["s1": ["a"]], ["s1": ["a"], "s2": ["a"]]), ["s2"])
    }

    func testNoSurveyIdsGivesNothing() {
        AssertEqual(toActivate([], ["s1": ["a"]], nil), [])
    }

    // ---- record ----

    func testRecordAddsUuidsToANilRecord() {
        AssertEqual(StudyManagerLogic.recordApplied(nil, surveyId: "s1", uuids: ["a", "b"]), ["s1": ["a", "b"]])
    }

    // ids are kept forever (SR5-Q3 C): nothing is dropped, other surveys are untouched, no duplicates are added
    func testRecordKeepsEverythingAndAddsNoDuplicates() {
        let before = ["s1": ["a", "b"], "s2": ["z"]]
        AssertEqual(StudyManagerLogic.recordApplied(before, surveyId: "s1", uuids: ["b", "c"]), ["s1": ["a", "b", "c"], "s2": ["z"]])
    }

    func testRecordWithNoUuidsChangesNothing() {
        AssertEqual(StudyManagerLogic.recordApplied(["s1": ["a"]], surveyId: "s1", uuids: []), ["s1": ["a"]])
        AssertEqual(StudyManagerLogic.recordApplied(nil, surveyId: "s1", uuids: []), [:])
    }

    // the whole flow: apply, then the same push again is skipped, a resend with a new uuid is new
    func testRecordThenSameAndNewPush() {
        var applied = StudyManagerLogic.recordApplied(nil, surveyId: "s1", uuids: ["a"])
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], applied), [])
        AssertEqual(toActivate(["s1"], ["s1": ["b"]], applied), ["s1"])
        applied = StudyManagerLogic.recordApplied(applied, surveyId: "s1", uuids: ["b"])
        AssertEqual(toActivate(["s1"], ["s1": ["a"]], applied), [])  // old one stays applied
        AssertEqual(toActivate(["s1"], ["s1": ["b"]], applied), [])
    }
}
