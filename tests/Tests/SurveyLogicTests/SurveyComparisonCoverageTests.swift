import BeiweCore
import ObjectMapper
import XCTest
@testable import AppSourceCopies

/*
 Survey comparison coverage (mSC1a). Content = question list (SR3-Q1 A), widened by Eli 2026-12-10 (BS5) with
 randomize, numberOfRandomQuestions and randomizeWithMemory. A changed field outside these is a
 snapshot update that keeps the object and its state (CR3). "existing" = test in SurveyContentChangedTests unless
 another file is named. "new" = test in this file. Expected verdict per field: content = replaced; snapshot = snapshotUpdated.

 GenericSurveyQuestion == (9 fields; the question list decides content)
 field | counts as content | existing test | new test | gap
 questionId (question_id) | yes: replaced | testQuestionIdFlips | testFieldQuestionIdIsContent | verdict (existing test checks Bool only)
 prompt (question_text) | yes: replaced | testPromptFlips | testFieldPromptIsContent | verdict (existing test checks Bool only)
 prompt (prompt key) | yes: replaced | none | testPromptKeyEqualsQuestionTextKey, testPromptKeyDifferentTextIsContent | closed
 questionType | yes: replaced | testQuestionTypeFlips | testFieldQuestionTypeIsContent | verdict (existing test checks Bool only)
 maxValue (max) | yes: replaced | testMaxFlips | testFieldMaxIsContent, testMaxGivenAsIntMatchesStringForm | closed (int form)
 minValue (min) | yes: replaced | testMinFlips | testFieldMinIsContent | verdict (existing test checks Bool only)
 selectionValues (answers) | yes: replaced | testAnswerChoicesFlip | testFieldSelectionValuesIsContent, testNilAndEmptySelectionValuesAreSame | closed (nil form)
 textFieldType | yes: replaced | testTextFieldTypeFlips | testFieldTextFieldTypeIsContent | verdict (existing test checks Bool only)
 displayIf (display_if) | yes: replaced | testDisplayLogicFlips, testDisplayLogicKeyOrderDoesNotMatter | testFieldDisplayIfIsContent, testNestedDisplayLogicOneLevelDeep, testNilVersusEmptyDisplayLogicIsSame, testNilVersusNonEmptyDisplayLogicDiffers, testEmptyVersusNonEmptyDisplayLogicDiffers, testNilVersusEmptyDisplayLogicKeepsStoredStateBothWays, testEmptyDisplayLogicEqualsEmpty | closed; nil vs {} = same (MSC1-Q1, mSF1)
 required | yes: replaced | testRequiredFlips | testFieldRequiredIsContent | verdict (existing test checks Bool only)

 Survey == (13 fields; questions and the three randomization settings count as content, Eli 2026-12-10)
 field | counts as content | existing test | new test | gap
 surveyId (_id) | no: snapshot only | none | testFieldSurveyIdIsSnapshotOnly | closed
 surveyType (survey_type) | no: snapshot only | testSettingsDoNotFlip (content side only) | testFieldSurveyTypeIsSnapshotOnly | closed (snapshot side)
 name | no: snapshot only | testTimingsNameAndFlagsDoNotFlip, testNameAndSettingsChangeAreSnapshotOnly | testFieldNameIsSnapshotOnly | verdict (existing test checks Bool only)
 timings | no: snapshot only | testTimingsOnlyChangeKeepsTheObjectAndItsState | testFieldTimingsIsSnapshotOnly | verdict (existing test checks Bool only)
 triggerOnFirstDownload | no: snapshot only | testTimingsNameAndFlagsDoNotFlip (content side only) | testFieldTriggerOnFirstDownloadIsSnapshotOnly | closed (snapshot side)
 randomize | yes: replaced (Eli 2026-12-10) | testRandomizeFlipsBothWays, testRandomizationSettingChangeReplacesFreshAndKeepsNotificationIds | testFieldRandomizeIsContent | closed
 numberOfRandomQuestions | yes: replaced (Eli 2026-12-10) | testNumberOfRandomQuestionsFlips, testRandomCountZeroAndMissingAreTheSame | testFieldNumberOfRandomQuestionsIsContent | closed
 randomizeWithMemory | yes: replaced (Eli 2026-12-10) | testRandomizeWithMemoryFlipsBothWays | testFieldRandomizeWithMemoryIsContent | closed
 questions | yes: replaced | testAddedRemovedAndReorderedQuestionsFlip, testContentChangeReplacesFreshAndKeepsNotificationIds | testQuestionListEmptyVersusNonEmpty, testQuestionAddedAtEnd..., testQuestionRemovedFromMiddle..., testQuestionsSwapped..., testDuplicateQuestionAppended... | closed
 audioSurveyType | no: snapshot only | testSettingsDoNotFlip (content side only) | testFieldAudioSurveyTypeIsSnapshotOnly | closed (snapshot side)
 audioSampleRate | no: snapshot only | testSettingsDoNotFlip (content side only) | testFieldAudioSampleRateIsSnapshotOnly | closed (snapshot side)
 audioBitrate | no: snapshot only | testSettingsDoNotFlip (content side only) | testFieldAudioBitrateIsSnapshotOnly | closed (snapshot side)
 alwaysAvailable | no: snapshot only | testTimingsNameAndFlagsDoNotFlip (content side), testAlwaysAvailableFollowsTheSameRules (no flip of the flag itself) | testFieldAlwaysAvailableIsSnapshotOnly | closed (snapshot side)

 Logic tables (this file): changedSurveyAction 8 rows (testChangedSurveyActionAllEightRows); forceCloseNeeded 12 rows
 (testForceCloseNeededAllTwelveRows); surveyListedBefore (3 tests); enqueueNotice (dedupe, add, order);
 applyDownloadedSurvey: replaced / snapshotUpdated / unchanged, nil-stored, completed trigger (old flags win).
 Helper compare_dict_of_string_to_anyobject: testDictCompare* (nil, nil vs empty, size, key, type, String, Int, Array, nested, empty).
 Not testable: the fatalError at the end of the helper (XCTest has no death test; reached only for a value type
 other than String/Int/NSArray/NSDictionary). Equivalent mutant: surveyListedBefore `>` vs `>=` in the tie branch.
 nil-stored replacement keeps mostRecentNotificationUUIDs (MSC1-Q1 finding 2, mSF1): testNilStoredBranch*.
*/

private let coverageQ1 = "11111111-0000-0000-0000-000000000001"  // fixture question 0 (slider)
private let coverageQ2 = "11111111-0000-0000-0000-000000000002"  // fixture question 1 (radio)

class SurveyComparisonCoverageTests: XCTestCase {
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
        survey { json in
            var content = json["content"] as! [[String: Any]]  // swiftlint:disable:this force_cast
            change(&content[index])
            json["content"] = content
        }
    }

    /// the payload's content list, to edit as a whole
    private func rawContent() -> [[String: Any]] {
        payload()["content"] as! [[String: Any]]  // swiftlint:disable:this force_cast
    }

    private func withQuestions(_ list: [[String: Any]]) -> Survey {
        survey { $0["content"] = list }
    }

    private func settings(_ change: @escaping (inout [String: Any]) -> Void) -> Survey {
        survey { json in
            var s = json["settings"] as! [String: Any]  // swiftlint:disable:this force_cast
            change(&s)
            json["settings"] = s
        }
    }

    private func contentChanged(_ a: Survey, _ b: Survey) -> Bool {
        StudyManagerLogic.surveyContentChanged(old: a.questions, new: b.questions, oldSettings: a.contentSettings, newSettings: b.contentSettings)
    }

    /// the stored object a download is applied to; answers, notification ids and changedAt are set so a
    /// change or a keep shows
    private func stored(_ s: Survey) -> ActiveSurvey {
        let a = ActiveSurvey(survey: s)
        a.bwAnswers = ["q": "a"]
        a.rkAnswers = Data([1, 2, 3])
        a.mostRecentNotificationUUIDs = "u1,u2"
        a.received = 99
        a.changedAt = 1234
        return a
    }

    private func isReplaced(_ result: DownloadedSurveyResult) -> Bool {
        if case .replaced = result { return true }
        return false
    }

    private func listed(_ at: Double, _ key: String, _ otherAt: Double, _ otherKey: String) -> Bool {
        StudyManagerLogic.surveyListedBefore(changedAt: at, key: key, otherChangedAt: otherAt, otherKey: otherKey)
    }

    /// the question list changed: fresh object, changedAt = now
    private func assertContentChange(_ old: Survey, _ new: Survey, line: UInt = #line) {
        XCTAssertTrue(contentChanged(old, new), line: line)
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: stored(old), downloaded: new, now: 5000) else {
            return XCTFail("expected replaced", line: line)
        }
        XCTAssertEqual(fresh.survey, new, line: line)
        XCTAssertEqual(fresh.changedAt, 5000, line: line)
    }

    /// a field outside the question list changed: snapshot follows, object, answers and changedAt kept
    private func assertSnapshotOnly(_ old: Survey, _ new: Survey, line: UInt = #line) {
        XCTAssertNotEqual(old, new, line: line)
        XCTAssertFalse(contentChanged(old, new), line: line)
        let existing = stored(old)
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated, line: line)
        XCTAssertEqual(existing.survey, new, line: line)
        XCTAssertEqual(existing.bwAnswers, ["q": "a"], line: line)
        XCTAssertEqual(existing.changedAt, 1234, line: line)
    }

    /// same definition: stored object left alone
    private func assertSameDefinition(_ old: Survey, _ new: Survey, line: UInt = #line) {
        XCTAssertEqual(old, new, line: line)
        XCTAssertFalse(contentChanged(old, new), line: line)
        let existing = stored(old)
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .unchanged, line: line)
        XCTAssertEqual(existing.changedAt, 1234, line: line)
    }

    // MARK: question fields (GenericSurveyQuestion ==, all 9 count as content)

    func testFieldQuestionIdIsContent() {
        assertContentChange(survey(), question(0) { $0["question_id"] = "other-id" })
    }

    func testFieldPromptIsContent() {
        assertContentChange(survey(), question(0) { $0["question_text"] = "How are you?" })
    }

    // prompt is read from `prompt` or `question_text`: the same text through either key is the same question
    func testPromptKeyEqualsQuestionTextKey() {
        assertSameDefinition(survey(), question(0) { json in
            json["question_text"] = nil
            json["prompt"] = "How do you feel?"
        })
    }

    func testPromptKeyDifferentTextIsContent() {
        assertContentChange(survey(), question(0) { json in
            json["question_text"] = nil
            json["prompt"] = "How are you?"
        })
    }

    func testFieldQuestionTypeIsContent() {
        assertContentChange(survey(), question(0) { $0["question_type"] = "checkbox" })
    }

    func testFieldMaxIsContent() {
        assertContentChange(survey(), question(0) { $0["max"] = "7" })
    }

    // the server sends max as a string or a number; both are the same value
    func testMaxGivenAsIntMatchesStringForm() {
        assertSameDefinition(survey(), question(0) { $0["max"] = 10 })
    }

    func testFieldMinIsContent() {
        assertContentChange(survey(), question(0) { $0["min"] = "0" })
    }

    func testFieldSelectionValuesIsContent() {
        assertContentChange(survey(), question(1) { $0["answers"] = [["text": "red"], ["text": "green"]] })
        assertContentChange(survey(), question(1) { $0["answers"] = nil })
    }

    // no answers key and an empty answers list are one value to the model ([])
    func testNilAndEmptySelectionValuesAreSame() {
        assertSameDefinition(survey(), question(0) { $0["answers"] = [Any]() })
    }

    func testFieldTextFieldTypeIsContent() {
        assertContentChange(survey(), question(2) { $0["text_field_type"] = "SINGLE_LINE_TEXT" })
    }

    func testFieldDisplayIfIsContent() {
        assertContentChange(survey(), question(2) { $0["display_if"] = nil })
        assertContentChange(survey(), question(0) { $0["display_if"] = ["==": [coverageQ2, 1]] })
    }

    // one level deep: the number inside a clause of the and-list (fixture: and[> [q1, 3], == [q2, 1]])
    func testNestedDisplayLogicOneLevelDeep() {
        let nested: [String: Any] = ["and": [[">": [coverageQ1, 4]], ["==": [coverageQ2, 1]]]]
        assertContentChange(survey(), question(2) { $0["display_if"] = nested })
    }

    // nil (no display logic) and {} are the same definition (MSC1-Q1: empty equals missing); render shows the
    // question for both. both directions: a one-sided check fixes only one of them
    func testNilVersusEmptyDisplayLogicIsSame() {
        assertSameDefinition(survey(), question(0) { $0["display_if"] = [String: Any]() })
        assertSameDefinition(question(0) { $0["display_if"] = [String: Any]() }, survey())
    }

    // empty equals missing, nothing more: real logic against nil or {} is still a content change
    func testNilVersusNonEmptyDisplayLogicDiffers() {
        let logic: [String: Any] = ["==": [coverageQ1, 1]]
        assertContentChange(survey(), question(0) { $0["display_if"] = logic })
        assertContentChange(question(0) { $0["display_if"] = logic }, survey())
    }

    func testEmptyVersusNonEmptyDisplayLogicDiffers() {
        let logic: [String: Any] = ["==": [coverageQ1, 1]]
        let empty = question(0) { $0["display_if"] = [String: Any]() }
        let real = question(0) { $0["display_if"] = logic }
        assertContentChange(empty, real)
        assertContentChange(real, empty)
        // question 2 carries logic in the fixture: dropping it to {} is a change too
        assertContentChange(survey(), question(2) { $0["display_if"] = [String: Any]() })
        assertContentChange(question(2) { $0["display_if"] = [String: Any]() }, survey())
    }

    // a download that swaps nil for {} (or back) keeps the stored object, its answers and notification ids
    func testNilVersusEmptyDisplayLogicKeepsStoredStateBothWays() {
        let empty = question(0) { $0["display_if"] = [String: Any]() }
        for (old, new) in [(survey(), empty), (empty, survey())] {
            let existing = stored(old)
            XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .unchanged)
            XCTAssertEqual(existing.bwAnswers, ["q": "a"])
            XCTAssertEqual(existing.rkAnswers, Data([1, 2, 3]))
            XCTAssertEqual(existing.mostRecentNotificationUUIDs, "u1,u2")
            XCTAssertEqual(existing.received, 99)
            XCTAssertEqual(existing.changedAt, 1234)
        }
    }

    func testEmptyDisplayLogicEqualsEmpty() {
        let empty = question(0) { $0["display_if"] = [String: Any]() }
        assertSameDefinition(empty, question(0) { $0["display_if"] = [String: Any]() })
    }

    func testFieldRequiredIsContent() {
        assertContentChange(survey(), question(0) { $0["required"] = false })
    }

    // MARK: question list: order, length, duplicates

    func testQuestionListEmptyVersusNonEmpty() {
        let empty = withQuestions([])
        assertContentChange(survey(), empty)
        assertContentChange(empty, survey())
    }

    func testQuestionAddedAtEndIsContent() {
        var list = rawContent()
        list.append(["question_id": "33333333-0000-0000-0000-000000000009", "question_text": "New",
                     "question_type": "info_text_box"])
        assertContentChange(survey(), withQuestions(list))
    }

    func testQuestionRemovedFromMiddleIsContent() {
        var list = rawContent()
        list.remove(at: 1)
        assertContentChange(survey(), withQuestions(list))
    }

    func testQuestionsSwappedIsContent() {
        var list = rawContent()
        list.swapAt(0, 1)
        assertContentChange(survey(), withQuestions(list))
    }

    func testDuplicateQuestionAppendedIsContent() {
        var list = rawContent()
        list.append(list[0])
        assertContentChange(survey(), withQuestions(list))
    }

    // MARK: survey fields outside the question list (Survey ==, all 13 compared; snapshot only, except the three
    // randomization settings, which are content since Eli 2026-12-10)

    func testFieldSurveyIdIsSnapshotOnly() {
        assertSnapshotOnly(survey(), survey { $0["_id"] = "bbbbbbbbbbbbbbbbbbbbbbb9" })
    }

    func testFieldSurveyTypeIsSnapshotOnly() {
        assertSnapshotOnly(survey(), survey { $0["survey_type"] = "audio_survey" })
    }

    func testFieldNameIsSnapshotOnly() {
        assertSnapshotOnly(survey(), survey { $0["name"] = "Renamed" })
    }

    func testFieldTimingsIsSnapshotOnly() {
        assertSnapshotOnly(survey(), survey { $0["timings"] = [[0, 3600], [], [], [], [], [], []] })
    }

    func testFieldTriggerOnFirstDownloadIsSnapshotOnly() {
        assertSnapshotOnly(survey(), settings { $0["trigger_on_first_download"] = false })
    }

    // Eli 2026-12-10 (BS5): the three randomization settings were snapshot only (testField...IsSnapshotOnly); now content
    func testFieldRandomizeIsContent() {
        assertContentChange(survey(), settings { $0["randomize"] = false })
    }

    func testFieldNumberOfRandomQuestionsIsContent() {
        assertContentChange(survey(), settings { $0["number_of_random_questions"] = 3 })
        assertContentChange(survey(), settings { $0["number_of_random_questions"] = nil })
    }

    func testFieldRandomizeWithMemoryIsContent() {
        assertContentChange(survey(), settings { $0["randomize_with_memory"] = false })
    }

    func testFieldAudioSurveyTypeIsSnapshotOnly() {
        assertSnapshotOnly(survey(), settings { $0["audio_survey_type"] = "raw" })
    }

    func testFieldAudioSampleRateIsSnapshotOnly() {
        assertSnapshotOnly(survey(), settings { $0["sample_rate"] = 22050 })
    }

    func testFieldAudioBitrateIsSnapshotOnly() {
        assertSnapshotOnly(survey(), settings { $0["bit_rate"] = 32000 })
    }

    func testFieldAlwaysAvailableIsSnapshotOnly() {
        assertSnapshotOnly(survey(), settings { $0["always_available"] = true })
    }

    // MARK: changedSurveyAction, all 8 rows (definitionChanged, contentChanged, isCompletedTrigger)

    func testChangedSurveyActionAllEightRows() {
        let rows: [(Bool, Bool, Bool, ChangedSurveyAction)] = [
            (false, false, false, .leave),
            (false, false, true, .leave),
            (false, true, false, .leave),
            (false, true, true, .leave),
            (true, false, false, .updateSnapshot),
            (true, false, true, .updateSnapshot),
            (true, true, false, .replaceFresh),
            (true, true, true, .updateSnapshot),
        ]
        XCTAssertEqual(rows.count, 8)
        for (definitionChanged, contentChanged, completed, expected) in rows {
            XCTAssertEqual(
                StudyManagerLogic.changedSurveyAction(definitionChanged: definitionChanged,
                                                      contentChanged: contentChanged,
                                                      isCompletedTrigger: completed),
                expected, "definition \(definitionChanged) content \(contentChanged) completed \(completed)")
        }
    }

    // MARK: forceCloseNeeded, all 12 rows (action x isOpen x isSubmitted); only one row is true

    func testForceCloseNeededAllTwelveRows() {
        let rows: [(ChangedSurveyAction, Bool, Bool, Bool)] = [
            (.leave, false, false, false),
            (.leave, false, true, false),
            (.leave, true, false, false),
            (.leave, true, true, false),
            (.updateSnapshot, false, false, false),
            (.updateSnapshot, false, true, false),
            (.updateSnapshot, true, false, false),
            (.updateSnapshot, true, true, false),
            (.replaceFresh, false, false, false),
            (.replaceFresh, false, true, false),
            (.replaceFresh, true, false, true),
            (.replaceFresh, true, true, false),
        ]
        XCTAssertEqual(rows.count, 12)
        for (action, isOpen, isSubmitted, expected) in rows {
            XCTAssertEqual(
                StudyManagerLogic.forceCloseNeeded(action: action, isOpen: isOpen, isSubmitted: isSubmitted),
                expected, "\(action) open \(isOpen) submitted \(isSubmitted)")
        }
    }

    // MARK: surveyListedBefore (SR3-Q7): newer first, tie by key

    func testSurveyListedBeforeNewerFirstInBothOrders() {
        XCTAssertTrue(listed(200, "zeta", 100, "alpha"))  // newer first, even when its name sorts last
        XCTAssertFalse(listed(100, "alpha", 200, "zeta"))
    }

    func testSurveyListedBeforeTieByKeyInBothOrders() {
        XCTAssertTrue(listed(100, "alpha", 100, "beta"))
        XCTAssertFalse(listed(100, "beta", 100, "alpha"))
    }

    func testSurveyListedBeforeEqualKeysNeitherWay() {
        XCTAssertFalse(listed(100, "same", 100, "same"))
    }

    // MARK: enqueueNotice: one dialog per message, arrival order kept

    func testEnqueueNoticeEmptyQueueAddsOne() {
        XCTAssertEqual(StudyManagerLogic.enqueueNotice([], .removed), [.removed])
    }

    func testEnqueueNoticeDedupesEachKind() {
        XCTAssertEqual(StudyManagerLogic.enqueueNotice([.removed], .removed), [.removed])
        XCTAssertEqual(StudyManagerLogic.enqueueNotice([.contentChanged, .removed], .contentChanged),
                       [.contentChanged, .removed])
    }

    func testEnqueueNoticeKeepsArrivalOrder() {
        var queue = StudyManagerLogic.enqueueNotice([], .removed)
        queue = StudyManagerLogic.enqueueNotice(queue, .contentChanged)
        XCTAssertEqual(queue, [.removed, .contentChanged])
    }

    // MARK: applyDownloadedSurvey outcomes

    func testApplyIdenticalIsUnchangedAndKeepsChangedAt() {
        assertSameDefinition(survey(), survey())
    }

    func testApplySnapshotUpdateKeepsChangedAt() {
        let existing = stored(survey())
        let new = survey { $0["timings"] = [[0, 3600], [], [], [], [], [], []] }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertEqual(existing.changedAt, 1234)
    }

    func testApplyReplaceKeepsNotificationIdsAndSetsChangedAt() {
        let existing = stored(survey())
        let new = question(0) { $0["question_text"] = "How are you?" }
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: new, now: 5000) else {
            return XCTFail("expected replaced")
        }
        XCTAssertEqual(fresh.mostRecentNotificationUUIDs, "u1,u2")
        XCTAssertEqual(fresh.changedAt, 5000)
        XCTAssertTrue(fresh.bwAnswers.isEmpty)
        XCTAssertEqual(existing.changedAt, 1234)  // the replaced object is not edited
    }

    func testApplyWithNoStoredSurveyReplacesWithFresh() {
        let existing = ActiveSurvey(survey: survey())
        existing.survey = nil
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: survey(), now: 5000) else {
            return XCTFail("expected replaced when no survey is stored")
        }
        XCTAssertEqual(fresh.survey, survey())
        XCTAssertEqual(fresh.changedAt, 5000)
    }

    // BS4: a finished trigger-only survey takes a content change as a snapshot only
    func testCompletedTriggerContentChangeIsSnapshotOnly() {
        let existing = stored(survey())
        existing.isComplete = true
        let new = question(0) { $0["question_text"] = "How are you?" }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertTrue(existing.isComplete)
        XCTAssertEqual(existing.changedAt, 1234)
    }

    // BS4 reads the stored object's flags (old), not the downloaded ones
    func testCompletedTriggerReadsStoredFlagsNotDownloaded() {
        let existing = stored(survey())
        existing.isComplete = true
        let new = survey { json in
            var s = json["settings"] as! [String: Any]  // swiftlint:disable:this force_cast
            s["always_available"] = true
            s["trigger_on_first_download"] = false
            json["settings"] = s
            var content = json["content"] as! [[String: Any]]  // swiftlint:disable:this force_cast
            content[0]["question_text"] = "How are you?"
            json["content"] = content
        }
        XCTAssertEqual(applyDownloadedSurvey(to: existing, downloaded: new, now: 5000), .snapshotUpdated)
        XCTAssertEqual(existing.survey, new)
        XCTAssertTrue(existing.isComplete)
    }

    // MSC1-Q1 finding 2: a stored object with no survey is replaced by a fresh one that takes over the
    // notification ids, as the content-change replace does (Eli: "it should add the uuids to thing it instantiates")
    func testNilStoredBranchKeepsNotificationIds() {
        let existing = ActiveSurvey(survey: survey())
        existing.survey = nil
        existing.mostRecentNotificationUUIDs = "u1,u2"
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: survey(), now: 5000) else {
            return XCTFail("expected replaced")
        }
        XCTAssertFalse(fresh === existing)
        XCTAssertEqual(fresh.mostRecentNotificationUUIDs, "u1,u2")
        XCTAssertEqual(fresh.survey, survey())
        XCTAssertEqual(fresh.changedAt, 5000)
    }

    // no ids stored: the fresh object has none either (nothing invented)
    func testNilStoredBranchWithoutNotificationIdsStaysEmpty() {
        let existing = ActiveSurvey(survey: survey())
        existing.survey = nil
        existing.mostRecentNotificationUUIDs = nil
        guard case .replaced(let fresh) = applyDownloadedSurvey(to: existing, downloaded: survey(), now: 5000) else {
            return XCTFail("expected replaced")
        }
        XCTAssertNil(fresh.mostRecentNotificationUUIDs)
    }

    // MARK: compare_dict_of_string_to_anyobject, one branch per test (display_if values)

    func testDictCompareBothNilIsSame() {
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: nil, rhs: nil))
    }

    func testDictCompareOneNilDiffers() {
        let dict: [String: AnyObject] = ["a": "x" as AnyObject]
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: dict, rhs: nil))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: nil, rhs: dict))
    }

    func testDictCompareDifferentSizeDiffers() {
        let one: [String: AnyObject] = ["a": 1 as AnyObject]
        let two: [String: AnyObject] = ["a": 1 as AnyObject, "b": 2 as AnyObject]
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: one, rhs: two))
    }

    func testDictCompareMissingKeyDiffers() {
        let a: [String: AnyObject] = ["a": "x" as AnyObject]
        let b: [String: AnyObject] = ["b": "x" as AnyObject]
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: a, rhs: b))
    }

    // a string "1" and an int 1 are different values, not one value written two ways
    func testDictCompareValueTypeDiffers() {
        let a: [String: AnyObject] = ["a": "1" as AnyObject]
        let b: [String: AnyObject] = ["a": 1 as AnyObject]
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: a, rhs: b))
    }

    func testDictCompareStringValues() {
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: ["a": "x" as AnyObject], rhs: ["a": "x" as AnyObject]))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: ["a": "x" as AnyObject], rhs: ["a": "y" as AnyObject]))
    }

    func testDictCompareIntValues() {
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: ["a": 1 as AnyObject], rhs: ["a": 1 as AnyObject]))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: ["a": 1 as AnyObject], rhs: ["a": 2 as AnyObject]))
    }

    func testDictCompareArrayValues() {
        let a: [String: AnyObject] = ["a": [1, 2] as AnyObject]
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: a, rhs: ["a": [1, 2] as AnyObject]))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: a, rhs: ["a": [1, 3] as AnyObject]))
    }

    func testDictCompareNestedDictionaryRecurses() {
        let a: [String: AnyObject] = ["a": ["x": "1"] as AnyObject]
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: a, rhs: ["a": ["x": "1"] as AnyObject]))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: a, rhs: ["a": ["x": "2"] as AnyObject]))
    }

    func testDictCompareNilVersusEmptyIsSameBothWays() {
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: nil, rhs: [:]))
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: [:], rhs: nil))
    }

    func testDictCompareEmptyVersusNonEmptyDiffers() {
        let dict: [String: AnyObject] = ["a": "x" as AnyObject]
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: [:], rhs: dict))
        XCTAssertFalse(compare_dict_of_string_to_anyobject(lhs: dict, rhs: [:]))
    }

    func testDictCompareEmptyDictionariesAreSame() {
        XCTAssertTrue(compare_dict_of_string_to_anyobject(lhs: [:], rhs: [:]))
    }

}
