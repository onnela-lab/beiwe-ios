import XCTest

private func forwardButton(_ app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label IN %@", UIText.forward)).firstMatch
}

/// a hidden view can stay in the accessibility tree, so "exists" alone does not mean on screen
private func isTappable(_ element: XCUIElement) -> Bool {
    element.exists && element.isHittable
}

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

    // BS15: slider compare values truncate to Int like choice values; pins the bug, flip the fixture when fixed
    func testSliderDecimalCompareTruncates_currentBehavior_BS15() {
        runScenario("bs15_slider_decimal_truncates_current_behavior")
    }

    // BS15 contrast: numeric free response compares as Double; a BS15 fix must leave this unchanged
    func testNumericDecimalCompareIsNotTruncated() { runScenario("bs15_numeric_decimal_not_truncated") }

    // MARK: - open bugs: current behavior (A2); the two crash tests fail until fixed (uij --expect-fail lists them;
    // XCTExpectFailure cannot absorb an app crash, it is reported outside the block)

    // BS16: a negative "number of random questions" (the backend does not validate it) crashes the survey screen
    func testNegativeRandomCountStillOpensSurvey_BS16() {
        launchSeeded(surveys: ["negative_random_count"])
        openSurvey("negative_random_count")
        let page = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Negative random page")).firstMatch
        AssertTrue(page.waitForExistence(timeout: 10), "BS16: no survey page after open")
    }

    // BS25: duplicate question ids make ResearchKit throw when the survey opens (old or API-made surveys)
    func testDuplicateQuestionIdsStillOpenSurvey_BS25() {
        launchSeeded(surveys: ["duplicate_ids"])
        openSurvey("duplicate_ids")
        AssertTrue(app.staticTexts["First page with a duplicated id"].waitForExistence(timeout: 10),
                   "BS25: no first page after open")
    }

    // BS20: stepViewControllerWillAppear tries to rename the first page button to "Continue" but it still reads
    // "Get Started"; pins current behavior, swap the labels when fixed
    func testFirstPageButtonReadsGetStarted_currentBehavior_BS20() {
        launchSeeded(surveys: ["basic"])
        openSurvey("basic")
        AssertTrue(app.staticTexts["Welcome to the UI basic survey."].waitForExistence(timeout: 10), "first page not shown")
        AssertTrue(app.buttons["Get Started"].waitForExistence(timeout: 5),
                   "BS20: first page button label changed; screen:\n\(app.debugDescription)")
        AssertFalse(app.buttons["Continue"].exists)
    }

    // BS21: with call_clinician_button_enabled false the call button must never be tappable; it stays in the
    // accessibility tree (exists == true pins that, flip when fixed)
    func testDisabledCallClinicianButtonIsNotTappable_BS21() {
        launchSeeded(surveys: ["basic"])
        AssertTrue(surveyCell("basic").waitForExistence(timeout: 20), "main screen did not load")
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Clinician")).firstMatch
        AssertTrue(button.exists, "BS21 current behavior: hidden button still in the accessibility tree")
        AssertFalse(isTappable(button), "BS21: disabled call button is tappable")
        AssertFalse(isTappable(app.staticTexts["Have Questions?"]), "BS21: hidden label is on screen")
    }

    // GH53, GH75, GH85: on a required question Next appears only once it is answered, and the stashed button
    // comes back and works on the next required question (it went missing or dead there)
    func testRequiredQuestionsShowNextOnlyOnceAnswered_GH53() {
        launchSeeded(surveys: ["required_questions"])
        openSurvey("required_questions")
        for (question, choice) in [("Required question one", "Apple"), ("Required question two", "Cherry")] {
            AssertTrue(app.staticTexts[question].waitForExistence(timeout: 10), "\(question) not shown")
            AssertFalse(isTappable(forwardButton(app)), "\(question): Next shown before an answer")
            app.staticTexts[choice].tap()
            AssertTrue(forwardButton(app).waitForExistence(timeout: 5) && isTappable(forwardButton(app)),
                       "\(question): no Next after answering; screen:\n\(app.debugDescription)")
            tapForward()
        }
        AssertTrue(app.staticTexts["End of required survey."].waitForExistence(timeout: 10), "GH75: Next did not advance")
    }

    /// GH53 (issue #53 steps): Back from an unanswered required question to an answered one must show a working
    /// Next. No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredQuestionNextButtonAfterBackNavigation_GH53() {
        launchSeeded(surveys: ["required_questions"])
        openSurvey("required_questions")
        AssertTrue(app.staticTexts["Required question one"].waitForExistence(timeout: 10), "question one not shown")
        app.staticTexts["Apple"].tap()
        tapForward()
        AssertTrue(app.staticTexts["Required question two"].waitForExistence(timeout: 10), "question two not shown")
        AssertFalse(isTappable(forwardButton(app)), "question two: Next shown before an answer")
        tapSurveyBack(leaving: "Required question two")
        AssertTrue(app.staticTexts["Required question one"].waitForExistence(timeout: 10), "Back did not reach question one")
        AssertTrue(forwardButton(app).waitForExistence(timeout: 5) && isTappable(forwardButton(app)),
                   "GH53: no Next on answered question one after Back; screen:\n\(app.debugDescription)")
        tapForward()
        AssertTrue(app.staticTexts["Required question two"].waitForExistence(timeout: 10),
                   "GH53: Next after Back did not advance to question two")
    }

    /// GH53 variants: radio and slider, Back twice, re-enter and leave again; Next must follow the answered state.
    func testRequiredBackPathsRadioAndSlider_GH53() {
        continueAfterFailure = true  // exploration: report every step that breaks
        launchSeeded(surveys: ["required_back_paths"])
        openSurvey("required_back_paths")
        func on(_ text: String) {
            AssertTrue(app.staticTexts[text].waitForExistence(timeout: 10), "\(text) not shown")
        }
        func next(_ shown: Bool, _ where_: String, line: UInt = #line) {
            if shown {
                AssertTrue(forwardButton(app).waitForExistence(timeout: 5) && isTappable(forwardButton(app)),
                           "GH53 \(where_): no Next", line: line)
            } else {
                AssertFalse(isTappable(forwardButton(app)), "GH53 \(where_): Next shown unanswered", line: line)
            }
        }
        on("Required back radio one"); next(false, "rb-1 start")
        app.staticTexts["Alpha"].tap(); next(true, "rb-1 answered")
        tapForward()
        on("Required back slider two"); next(false, "rb-2 start")
        setSlider(app.sliders.firstMatch, value: 3); next(true, "rb-2 answered")
        tapForward()
        on("Required back radio three"); next(false, "rb-3 start")
        tapSurveyBack(leaving: "Required back radio three")
        on("Required back slider two"); next(true, "rb-2 after Back from rb-3")
        tapSurveyBack(leaving: "Required back slider two")
        on("Required back radio one"); next(true, "rb-1 after second Back")
        tapForward()
        on("Required back slider two"); next(true, "rb-2 forward again")
        tapForward()
        on("Required back radio three"); next(false, "rb-3 again")
        app.staticTexts["Gamma"].tap(); next(true, "rb-3 answered")
        tapForward()
        on("Required back slider four"); next(false, "rb-4 start")
        tapSurveyBack(leaving: "Required back slider four")
        on("Required back radio three"); next(true, "rb-3 after Back from rb-4")
        tapForward()
        on("Required back slider four"); next(false, "rb-4 again")
        setSlider(app.sliders.firstMatch, value: 2); next(true, "rb-4 answered")
        tapForward()
        on("End of required back survey.")
    }

    /// GH53/GH75 fast variant: answer and Next tapped back to back, then Back and forward.
    func testRequiredRadioFastTapsKeepNextWorking_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_paths"])
        openSurvey("required_back_paths")
        AssertTrue(app.staticTexts["Required back radio one"].waitForExistence(timeout: 10), "rb-1 not shown")
        app.staticTexts["Alpha"].tap()
        AssertTrue(forwardButton(app).waitForExistence(timeout: 5), "rb-1: no Next")
        let nextPoint = forwardButton(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        app.staticTexts["Beta"].doubleTap()
        nextPoint.tap()
        AssertTrue(app.staticTexts["Required back slider two"].waitForExistence(timeout: 10), "GH75: fast Next did not advance")
        tapSurveyBack(leaving: "Required back slider two")
        AssertTrue(app.staticTexts["Required back radio one"].waitForExistence(timeout: 10), "rb-1 not shown after Back")
        AssertTrue(forwardButton(app).waitForExistence(timeout: 5) && isTappable(forwardButton(app)), "GH53: no Next after Back")
        app.staticTexts["Alpha"].doubleTap()
        nextPoint.tap()
        AssertTrue(app.staticTexts["Required back slider two"].waitForExistence(timeout: 10), "GH75: Next dead after fast re-answer")
    }

    // GH73: cancelling on the last question must not submit; submit runs only when the finished card loads
    func testCancelOnLastQuestionKeepsSurveyListed_GH73() {
        launchSeeded(surveys: ["cancel_last_question"], activeSurveyKeys: ["cancel_last_question"])
        openSurvey("cancel_last_question")
        AssertTrue(app.staticTexts["Intro page of the cancel survey."].waitForExistence(timeout: 10), "intro not shown")
        tapForward()
        AssertTrue(app.staticTexts["Last question before submit"].waitForExistence(timeout: 10), "last question not shown")
        answer(["type": "choice", "values": ["Left"]])
        let cancel = app.buttons["Cancel"]
        AssertTrue(cancel.waitForExistence(timeout: 5), "no Cancel button")
        cancel.tap()
        AssertTrue(cancel.waitUntilGone(timeout: 10), "survey did not close")
        AssertFalse(app.staticTexts[UIText.submitted].exists, "GH73: finished card shown after cancel")
        AssertTrue(surveyCell("cancel_last_question").waitForExistence(timeout: 10), "GH73: survey left the list after cancel")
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
