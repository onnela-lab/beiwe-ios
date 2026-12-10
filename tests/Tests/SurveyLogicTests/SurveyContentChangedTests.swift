import BeiweCore
import ObjectMapper
import XCTest
@testable import AppSourceCopies

/// BS6 part 2: what counts as a content change (SR3-Q1 A: the question list; widened by Eli 2026-12-10, BS5: also
/// randomize, number of random questions, randomize with memory), and what a downloaded survey does to the stored one
/// (CR3: content change replaces fresh, anything else only updates the snapshot).
class SurveyContentChangedTests: XCTestCase {
    private func payload() -> [String: Any] {
        (loadFixture("survey_download_payload") as! [[String: Any]])[0]  // swiftlint:disable:this force_cast
    }

    private func survey(_ change: (inout [String: Any]) -> Void = { _ in }) -> Survey {
        var json = payload()
        change(&json)
        return Mapper<Survey>().map(JSON: json)!
    }

    /// edit question `index` of the payload's content list
    private func question(_ index: Int, _ change: @escaping (inout [String: Any]) -> Void) -> Survey {
        return survey { json in
            var content = json["content"] as! [[String: Any]]  // swiftlint:disable:this force_cast
            change(&content[index])
            json["content"] = content
        }
    }

    private func settings(_ change: @escaping (inout [String: Any]) -> Void) -> Survey {
        return survey { json in
            var s = json["settings"] as! [String: Any]  // swiftlint:disable:this force_cast
            change(&s)
            json["settings"] = s
        }
    }

    private func contentChanged(_ a: Survey, _ b: Survey) -> Bool {
        StudyManagerLogic.surveyContentChanged(old: a.questions, new: b.questions, oldSettings: a.contentSettings, newSettings: b.contentSettings)
    }

    // MARK: each content field flips

    func testSamePayloadIsNotAChange() {
        XCTAssertFalse(contentChanged(survey(), survey()))
    }

    func testQuestionIdFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["question_id"] = "other-id" }))
    }

    func testPromptFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["question_text"] = "How are you?" }))
    }

    func testQuestionTypeFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["question_type"] = "checkbox" }))
    }

    func testAnswerChoicesFlip() {
        XCTAssertTrue(contentChanged(survey(), question(1) { $0["answers"] = [["text": "red"], ["text": "green"]] }))
        XCTAssertTrue(contentChanged(survey(), question(1) { $0["answers"] = [["text": "red"]] }))
    }

    func testMinFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["min"] = "0" }))
    }

    func testMaxFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["max"] = "7" }))
    }

    func testTextFieldTypeFlips() {
        XCTAssertTrue(contentChanged(survey(), question(2) { $0["text_field_type"] = "SINGLE_LINE_TEXT" }))
    }

    func testDisplayLogicFlips() {
        let changedValue = question(2) { $0["display_if"] = ["and": [[">": ["11111111-0000-0000-0000-000000000001", 4]]]] }
        XCTAssertTrue(contentChanged(survey(), changedValue))
        XCTAssertTrue(contentChanged(survey(), question(2) { $0["display_if"] = nil }))
    }

    func testRequiredFlips() {
        XCTAssertTrue(contentChanged(survey(), question(0) { $0["required"] = false }))
    }

    func testAddedRemovedAndReorderedQuestionsFlip() {
        let base = survey()
        let removed = survey { json in json["content"] = Array((json["content"] as! [[String: Any]]).dropLast()) }  // swiftlint:disable:this force_cast
        XCTAssertTrue(contentChanged(base, removed))
        XCTAssertTrue(contentChanged(removed, base))
        let reordered = survey { json in json["content"] = Array((json["content"] as! [[String: Any]]).reversed()) }  // swiftlint:disable:this force_cast
        XCTAssertTrue(contentChanged(base, reordered))
    }

    // MARK: fields outside the question list do not flip

    func testTimingsNameAndFlagsDoNotFlip() {
        let base = survey()
        XCTAssertFalse(contentChanged(base, survey { $0["timings"] = [[0, 3600], [], [], [], [], [], []] }))
        XCTAssertFalse(contentChanged(base, survey { $0["name"] = "Renamed" }))
        XCTAssertFalse(contentChanged(base, settings { $0["always_available"] = true }))
        XCTAssertFalse(contentChanged(base, settings { $0["trigger_on_first_download"] = false }))
    }

    // Eli 2026-12-10 (BS5): the three randomization lines moved to testRandomizationSettingsFlip below; the audio lines stay
    func testSettingsDoNotFlip() {
        let base = survey()
        XCTAssertFalse(contentChanged(base, settings { $0["audio_survey_type"] = "raw" }))
        XCTAssertFalse(contentChanged(base, settings { $0["sample_rate"] = 22050 }))
        XCTAssertFalse(contentChanged(base, settings { $0["bit_rate"] = 32000 }))
        XCTAssertFalse(contentChanged(base, survey { $0["survey_type"] = "audio_survey" }))
    }

    // two keys written in a different order are the same display logic
    func testDisplayLogicKeyOrderDoesNotMatter() {
        let a = ["or": [["==": ["q1", 1]]], "and": [[">": ["q2", 3]]]] as [String: Any]
        let b = ["and": [[">": ["q2", 3]]], "or": [["==": ["q1", 1]]]] as [String: Any]
        XCTAssertFalse(contentChanged(question(2) { $0["display_if"] = a }, question(2) { $0["display_if"] = b }))
    }

    // MARK: what a downloaded survey does to the stored one

    private func stored(_ s: Survey) -> ActiveSurvey {
        let a = ActiveSurvey(survey: s)
        a.bwAnswers = ["q": "a"]
        a.rkAnswers = Data([1, 2, 3])
        a.mostRecentNotificationUUIDs = "u1,u2"
        a.received = 99
        return a
    }

    func testIdenticalSurveyIsLeftAlone() {
        let existing = stored(survey())
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: survey(), now: 5000), .unchanged)
        XCTAssertEqual(existing.bwAnswers, ["q": "a"])
    }

    func testTimingsOnlyChangeKeepsTheObjectAndItsState() {
        let existing = stored(survey())
        let new = survey { $0["timings"] = [[0, 3600], [], [], [], [], [], []] }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertEqual(existing.survey, new)  // snapshot follows the download
        XCTAssertEqual(existing.bwAnswers, ["q": "a"])
        XCTAssertNotNil(existing.rkAnswers)
        XCTAssertEqual(existing.received, 99)
    }

    // Eli 2026-12-10 (BS5): `randomize = false` moved out of this list (it is content now, see the next tests);
    // audio settings and the flags stay snapshot only
    func testNameAndSettingsChangeAreSnapshotOnly() {
        for new in [survey { $0["name"] = "Renamed" }, settings { $0["audio_survey_type"] = "raw" },
                    settings { $0["always_available"] = true }, settings { $0["trigger_on_first_download"] = false },
                    settings { $0["sample_rate"] = 22050 }, settings { $0["bit_rate"] = 32000 }] {
            let existing = stored(survey())
            XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
            XCTAssertEqual(existing.bwAnswers, ["q": "a"])
        }
    }

    func testContentChangeReplacesFreshAndKeepsNotificationIds() {
        let existing = stored(survey())
        let new = question(0) { $0["question_text"] = "How are you?" }
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: new, now: 5000) else {
            return XCTFail("expected a fresh object")
        }
        XCTAssertFalse(fresh === existing)
        XCTAssertEqual(fresh.survey, new)
        XCTAssertTrue(fresh.bwAnswers.isEmpty)
        XCTAssertNil(fresh.rkAnswers)
        XCTAssertFalse(fresh.isComplete)
        XCTAssertEqual(fresh.mostRecentNotificationUUIDs, "u1,u2")
        XCTAssertEqual(fresh.changedAt, 5000)
    }

    // BS4: a finished trigger-only survey stays finished (hidden) whatever changed
    func testCompletedTriggerSurveyStaysCompleteOnContentChange() {
        let existing = stored(survey())  // fixture survey 0 is trigger-only
        existing.isComplete = true
        let new = question(0) { $0["question_text"] = "How are you?" }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertTrue(existing.isComplete)
        XCTAssertEqual(existing.survey, new)
    }

    // an always-available survey is not special: content change replaces, timings do not
    func testAlwaysAvailableFollowsTheSameRules() {
        let old = settings { $0["always_available"] = true }
        let timings = survey { json in
            var s = json["settings"] as! [String: Any]  // swiftlint:disable:this force_cast
            s["always_available"] = true
            json["settings"] = s
            json["timings"] = [[0, 1], [], [], [], [], [], []]
        }
        XCTAssertEqual(applyDownloadedSurvey(to: stored(old), downloaded: timings, now: 1), .snapshotUpdated)
        let content = survey { json in
            var s = json["settings"] as! [String: Any]  // swiftlint:disable:this force_cast
            s["always_available"] = true
            json["settings"] = s
            var c = json["content"] as! [[String: Any]]  // swiftlint:disable:this force_cast
            c[0]["required"] = false
            json["content"] = c
        }
        if case .replaced = applyDownloadedSurvey(to: stored(old), downloaded: content, now: 1) {} else { XCTFail("expected replaced") }
    }

    // MARK: pure decisions

    func testChangedSurveyAction() {
        let a = StudyManagerLogic.changedSurveyAction(definitionChanged:contentChanged:isCompletedTrigger:)
        XCTAssertEqual(a(false, false, false), .leave)
        XCTAssertEqual(a(false, true, false), .leave)
        XCTAssertEqual(a(true, false, false), .updateSnapshot)
        XCTAssertEqual(a(true, true, false), .replaceFresh)
        XCTAssertEqual(a(true, true, true), .updateSnapshot)
        XCTAssertEqual(a(true, false, true), .updateSnapshot)
    }

    func testForceCloseOnlyForAnOpenUnsubmittedReplacement() {
        let f = StudyManagerLogic.forceCloseNeeded(action:isOpen:isSubmitted:)
        XCTAssertTrue(f(.replaceFresh, true, false))
        XCTAssertFalse(f(.replaceFresh, false, false))  // CR3: not open, nothing to close
        XCTAssertFalse(f(.replaceFresh, true, true))    // already submitted: nothing left to restart
        XCTAssertFalse(f(.updateSnapshot, true, false))
        XCTAssertFalse(f(.leave, true, false))
    }

    func testNoticeKeysAndQueue() {
        XCTAssertEqual(SurveyNotice.contentChanged.messageKey, "survey_content_changed_restart")
        XCTAssertEqual(SurveyNotice.removed.messageKey, "survey_removed_by_study")
        var queue: [SurveyNotice] = []
        queue = StudyManagerLogic.enqueueNotice(queue, .contentChanged)
        queue = StudyManagerLogic.enqueueNotice(queue, .contentChanged)  // one dialog per message
        queue = StudyManagerLogic.enqueueNotice(queue, .removed)
        XCTAssertEqual(queue, [.contentChanged, .removed])
    }

    // MARK: button order (SR3-Q7)

    func testNewestFirstThenName() {
        let before = StudyManagerLogic.surveyListedBefore(changedAt:key:otherChangedAt:otherKey:)
        XCTAssertTrue(before(200, "b", 100, "a"))   // newer wins over name
        XCTAssertFalse(before(100, "a", 200, "b"))
        XCTAssertTrue(before(100, "a", 100, "b"))   // tie: name
        XCTAssertFalse(before(100, "b", 100, "a"))
    }

    func testOldRowsWithoutChangedAtDefaultToZero() {
        let a = Mapper<ActiveSurvey>().map(JSON: ["is_complete": false, "received": 1.0])!
        XCTAssertEqual(a.changedAt, 0)
        let b = stored(survey())
        XCTAssertGreaterThan(b.changedAt, 0)
        let round = Mapper<ActiveSurvey>().map(JSON: Mapper<ActiveSurvey>().toJSON(b))!
        XCTAssertEqual(round.changedAt, b.changedAt)
    }
}

// BS5 (Eli 2026-12-10): tests for the widened rule, in an extension to keep the class body short
extension SurveyContentChangedTests {
    // MARK: randomization settings flip (Eli 2026-12-10, BS5)

    // fixture: randomize true, number_of_random_questions 2, randomize_with_memory true
    func testRandomizeFlipsBothWays() {
        let on = survey()
        let off = settings { $0["randomize"] = false }
        XCTAssertTrue(contentChanged(on, off))
        XCTAssertTrue(contentChanged(off, on))
    }

    func testNumberOfRandomQuestionsFlips() {
        let base = survey()  // 2
        XCTAssertTrue(contentChanged(base, settings { $0["number_of_random_questions"] = 3 }))
        XCTAssertTrue(contentChanged(base, settings { $0["number_of_random_questions"] = nil }))  // number vs nil
        XCTAssertTrue(contentChanged(settings { $0["number_of_random_questions"] = nil }, base))  // nil vs number
    }

    func testRandomCountZeroAndMissingAreTheSame() {
        // BS16: values <= 0 become nil, so these are no change at all
        let missing = settings { $0["number_of_random_questions"] = nil }
        XCTAssertFalse(contentChanged(missing, settings { $0["number_of_random_questions"] = 0 }))
        XCTAssertFalse(contentChanged(missing, settings { $0["number_of_random_questions"] = -4 }))
    }

    func testRandomizeWithMemoryFlipsBothWays() {
        let on = survey()
        let off = settings { $0["randomize_with_memory"] = false }
        XCTAssertTrue(contentChanged(on, off))
        XCTAssertTrue(contentChanged(off, on))
    }

    func testEqualQuestionsAndEqualSettingsAreNoChange() {
        XCTAssertFalse(contentChanged(settings { $0["randomize"] = false }, settings { $0["randomize"] = false }))
        XCTAssertFalse(contentChanged(survey(), survey { $0["name"] = "Renamed" }))
    }

    // the pure function: questions equal, one setting at a time
    func testPureFunctionEachSettingAlone() {
        let base = SurveyContentSettings(randomize: true, numberOfRandomQuestions: 2, randomizeWithMemory: true)
        let q = [1, 2, 3]
        func changed(_ s: SurveyContentSettings) -> Bool {
            StudyManagerLogic.surveyContentChanged(old: q, new: q, oldSettings: base, newSettings: s)
        }
        XCTAssertFalse(changed(base))
        XCTAssertTrue(changed(SurveyContentSettings(randomize: false, numberOfRandomQuestions: 2, randomizeWithMemory: true)))
        XCTAssertTrue(changed(SurveyContentSettings(randomize: true, numberOfRandomQuestions: 3, randomizeWithMemory: true)))
        XCTAssertTrue(changed(SurveyContentSettings(randomize: true, numberOfRandomQuestions: nil, randomizeWithMemory: true)))
        XCTAssertTrue(changed(SurveyContentSettings(randomize: true, numberOfRandomQuestions: 2, randomizeWithMemory: false)))
        XCTAssertTrue(StudyManagerLogic.surveyContentChanged(old: q, new: [1, 2], oldSettings: base, newSettings: base))  // questions alone
    }

    // BS5 (Eli 2026-12-10): a download that only changes a randomization setting replaces the open survey fresh (new draw),
    // notification ids kept; each setting alone
    func testRandomizationSettingChangeReplacesFreshAndKeepsNotificationIds() {
        let changes: [(String, (inout [String: Any]) -> Void)] = [
            ("randomize", { $0["randomize"] = false }),
            ("number_of_random_questions", { $0["number_of_random_questions"] = 3 }),
            ("randomize_with_memory", { $0["randomize_with_memory"] = false })]
        for (name, change) in changes {
            let existing = stored(survey())  // answers, rkAnswers, notification ids "u1,u2"
            let new = settings(change)
            guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: new, now: 5000) else {
                XCTFail("\(name): expected a fresh object")
                continue
            }
            XCTAssertFalse(fresh === existing, name)
            XCTAssertEqual(fresh.survey, new, name)
            XCTAssertTrue(fresh.bwAnswers.isEmpty, name)
            XCTAssertNil(fresh.rkAnswers, name)
            XCTAssertEqual(fresh.mostRecentNotificationUUIDs, "u1,u2", name)
            XCTAssertEqual(fresh.changedAt, 5000, name)
        }
    }

    // BS5 (Eli 2026-12-10): a force-close follows from .replaceFresh (testForceCloseOnlyForAnOpenUnsubmittedReplacement),
    // so a settings-only change closes an open survey; shown here end to end for the decision
    func testSettingsOnlyChangeForceClosesAnOpenSurvey() {
        let existing = stored(survey())
        let new = settings { $0["randomize"] = false }
        let definitionChanged = existing.survey != new
        let action = StudyManagerLogic.changedSurveyAction(
            definitionChanged: definitionChanged, contentChanged: contentChanged(existing.survey!, new), isCompletedTrigger: false)
        XCTAssertEqual(action, .replaceFresh)
        XCTAssertTrue(StudyManagerLogic.forceCloseNeeded(action: action, isOpen: true, isSubmitted: false))
    }

    // BS5 (Eli 2026-12-10): the original complaint stays fixed, a daily timings shift keeps the object, answers and state
    func testDailyTimingsShiftWithRandomizationOnKeepsTheObject() {
        let existing = stored(survey())  // randomize on in the fixture
        let new = survey { $0["timings"] = [[0, 7200], [0, 7200], [], [], [], [], []] }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertEqual(existing.bwAnswers, ["q": "a"])
        XCTAssertNotNil(existing.rkAnswers)
        XCTAssertEqual(existing.received, 99)
    }

    // BS4 unchanged: a finished trigger-only survey keeps its state even when a randomization setting changes
    func testCompletedTriggerSurveyStaysCompleteOnRandomizeChange() {
        let existing = stored(survey())
        existing.isComplete = true
        let new = settings { $0["randomize"] = false }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertTrue(existing.isComplete)
        XCTAssertEqual(existing.survey, new)
    }
}
