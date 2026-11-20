import XCTest

/// Survey UI flows on a seeded study (no registration). Mirrors tests/Tests/SurveyLogicTests as UI flows;
/// inputs and expectations live in Fixtures/scenarios.json and Fixtures/surveys.json.
final class SurveyUITests: SeededSurveyTestCase {

    // MARK: - open, answer, submit

    func testBasicSurveyAllQuestionTypesSubmits() {
        runScenario("basic_all_question_types")
        // always-available surveys reset and stay listed
        XCTAssertTrue(surveyCell("basic").waitForExistence(timeout: 10))
    }

    // MARK: - display logic, numeric free response (NumericLogicTests, DoubleComparisonsTests)

    func testNumericEqual5() { runScenario("numeric_equal_5") }
    func testNumericBelow5() { runScenario("numeric_below_5") }
    func testNumericAbove5() { runScenario("numeric_above_5") }

    // MARK: - display logic, slider (IntComparisonsTests)

    func testSliderHigh() { runScenario("slider_high") }
    func testSliderLow() { runScenario("slider_low") }

    // MARK: - display logic, radio and checkbox (NumericLogicTests, NotEqualTests)

    func testRadioMatch() { runScenario("radio_match") }
    func testRadioNoMatch() { runScenario("radio_no_match") }
    func testCheckboxAnyMatch() { runScenario("checkbox_any_match") }
    func testCheckboxNoMatch() { runScenario("checkbox_no_match") }

    // MARK: - edge cases (testMissingTargetReturnsFalse, MalformedLogicTests, DisplayLogicBugTests)

    func testMissingTargetHidesQuestion() { runScenario("missing_target_hides_question") }
    func testNullComparisonShowsQuestion_BS9() { runScenario("bs9_null_comparison_shows_question") }
    // pins BS15, flip the fixture when fixed
    func testDecimalCompareTruncates_currentBehavior_BS15() { runScenario("bs15_decimal_compare_truncates_current_behavior") }

    // MARK: - bug fixes (inputs and expectations in scenarios.json)

    // BS18: a randomized survey with 0 random questions showed an empty survey; 0 means all (Android)
    func testRandomCountZeroShowsAllQuestions() { runScenario("bs18_random_count_zero_shows_all") }

    // BS22: display logic on the first question hid it; the first question always shows (Android)
    func testFirstQuestionShowsDespiteDisplayLogic() { runScenario("bs22_first_question_logic_ignored") }

    // BS23: a comparison value sent as a numeric string ("3", also quoted) was ignored and the question always showed
    func testNumericStringComparisonValueComparesLikeNumber() { runScenario("bs23_numeric_string_comparison_value") }

    // BS24: slider bounds "1.5" and "5.5" fell back to a 1 to 10 slider; they give 1 to 5 (Android getInt)
    func testDecimalSliderBoundsShowOneToFive() { runScenario("bs24_decimal_slider_bounds") }

    // BS26: an audio survey with empty content crashed on open; it shows Android's default prompt
    func testAudioSurveyWithoutContentShowsDefaultPrompt() {
        launchSeeded(surveys: ["audio_empty_content"])
        openSurvey("audio_empty_content")
        // too long for a subscript query (128 character limit)
        let prompt = app.staticTexts.matching(NSPredicate(format: "label == %@", UIText.audioDefaultPrompt)).firstMatch
        AssertTrue(prompt.waitForExistence(timeout: 10), "no default prompt; screen:\n\(app.debugDescription)")
    }

    // MARK: - survey list after submit

    func testOneTimeSurveyLeavesListAfterSubmit() {
        launchSeeded(surveys: ["one_time"], activeSurveyKeys: ["one_time"])
        openSurvey("one_time")
        XCTAssertEqual(walkSurvey("one_time", answers: [:]), ["o-only"])
        finishSurvey()
        XCTAssertTrue(surveyCell("one_time").waitUntilGone(timeout: 10))
    }

    func testTriggerOnDownloadSurveyListedThenLeavesAfterSubmit() {
        launchSeeded(surveys: ["trigger"])  // no ActiveSurvey seeded: trigger-on-first-download adds it
        openSurvey("trigger")
        XCTAssertEqual(walkSurvey("trigger", answers: [:]), ["t-only"])
        finishSurvey()
        XCTAssertTrue(surveyCell("trigger").waitUntilGone(timeout: 10))
    }
}
