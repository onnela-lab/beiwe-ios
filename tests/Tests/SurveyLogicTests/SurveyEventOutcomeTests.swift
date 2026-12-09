import BeiweCore
import XCTest

/// BS6: a push for a survey that is open keeps it (SR1); saved, unstarted and submitted surveys are replaced fresh
/// (SR2, SR6, CR2); a repeat of an applied event is ignored (SR5).
class SurveyEventOutcomeTests: XCTestCase {
    private func outcome(existing: Bool = true, isOpen: Bool = false, isSubmitted: Bool = false,
                         ids: [String] = ["new"], applied: [String] = []) -> SurveyEventOutcome {
        StudyManagerLogic.surveyEventOutcome(existing: existing, isOpen: isOpen, isSubmitted: isSubmitted, eventIds: ids, appliedIds: applied)
    }

    func testOpenSurveyWithNewEventIsKeptAndRetagged() {
        XCTAssertEqual(outcome(isOpen: true), .keepAndRetag)
    }

    func testOpenSurveyWithPartialOverlapIsKept() {
        XCTAssertEqual(outcome(isOpen: true, ids: ["old", "new"], applied: ["old"]), .keepAndRetag)
    }

    func testOpenSurveyWithEventWithoutIdsIsKept() {
        XCTAssertEqual(outcome(isOpen: true, ids: []), .keepAndRetag)
    }

    // saved = part-answered but not open: SR2, state cleared
    func testSavedNotOpenSurveyIsReplacedFresh() {
        XCTAssertEqual(outcome(isOpen: false), .replaceFresh)
    }

    // never started: SR6, the old id counts as missed
    func testUnstartedSurveyIsReplacedFresh() {
        XCTAssertEqual(outcome(isOpen: false, applied: ["old"]), .replaceFresh)
    }

    func testNoStoredSurveyIsReplacedFresh() {
        XCTAssertEqual(outcome(existing: false), .replaceFresh)
        XCTAssertEqual(outcome(existing: false, isOpen: true), .replaceFresh)
    }

    // CR2: submitted regular survey, new event: listed again with no saved state
    func testSubmittedSurveyWithNewEventIsReplacedFresh() {
        XCTAssertEqual(outcome(isSubmitted: true), .replaceFresh)
    }

    // submitted trigger-only survey: fresh and incomplete again (the new object starts incomplete)
    func testSubmittedTriggerSurveyWithNewEventIsReplacedFresh() {
        XCTAssertEqual(outcome(isSubmitted: true, applied: ["old"]), .replaceFresh)
    }

    func testSubmittedWinsOverOpenFlag() {
        XCTAssertEqual(outcome(isOpen: true, isSubmitted: true), .replaceFresh)
    }

    func testAlwaysAvailableOpenSurveyIsKept() {
        // always-available changes nothing here: only isOpen decides
        XCTAssertEqual(outcome(isOpen: true, applied: ["older"]), .keepAndRetag)
    }

    func testRepeatedEventIsIgnored() {
        XCTAssertEqual(outcome(isOpen: true, ids: ["a"], applied: ["a", "b"]), .ignore)
        XCTAssertEqual(outcome(isOpen: false, ids: ["a"], applied: ["a"]), .ignore)
        XCTAssertEqual(outcome(isSubmitted: true, ids: ["a"], applied: ["a"]), .ignore)
    }

    func testEventWithoutIdsIsNeverIgnored() {
        XCTAssertEqual(outcome(ids: [], applied: ["a"]), .replaceFresh)
    }
}
