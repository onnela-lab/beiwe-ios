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
    /// History: filed as issue #53 (Feb 2024, "known minor issue with required questions"); at one point thought to
    /// fail on current code. On 2026-12-01 it passes on the iOS 26.5 simulator (not reproduced); kept as a guard.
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

    /// GH53 checkbox: select, deselect (back to unanswered) and Back/forward over an unanswered required checkbox
    /// and the next question. No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored
    /// for tests.
    func testRequiredCheckboxSelectDeselectAndBack_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_types"])
        openSurvey("required_back_types")
        on("Required types checkbox one"); next(false, "rt-1 start")
        app.staticTexts["Apple"].tap(); next(true, "rt-1 Apple")
        app.staticTexts["Apple"].tap(); next(false, "rt-1 Apple deselected")
        app.staticTexts["Pear"].tap(); next(true, "rt-1 Pear")
        app.staticTexts["Apple"].tap(); next(true, "rt-1 Pear and Apple")
        tapForward()
        on("Required types text two"); next(false, "rt-2 start")
        tapSurveyBack(leaving: "Required types text two")
        on("Required types checkbox one"); next(true, "rt-1 after Back from rt-2")
        tapForward()
        on("Required types text two"); next(false, "rt-2 again")
        tapSurveyBack(leaving: "Required types text two")
        app.staticTexts["Apple"].tap(); app.staticTexts["Pear"].tap(); next(false, "rt-1 all deselected after Back")
        app.staticTexts["Pear"].tap(); next(true, "rt-1 Pear again")
        tapForward()
        on("Required types text two"); next(false, "rt-2 third time")
    }

    /// GH53 single-line text: type (keyboard up), Done, clear, Back/forward; Next must follow the text.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredTextAnswerClearAndBack_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_types"])
        openSurvey("required_back_types")
        on("Required types checkbox one")
        app.staticTexts["Apple"].tap(); tapForward()
        on("Required types text two"); next(false, "rt-2 start")
        typeText("hello"); print("UITEST rt-2 keyboard up, Next tappable: \(isTappable(forwardButton(app)))")
        hideKeyboard(); next(true, "rt-2 typed, keyboard hidden")
        tapSurveyBack(leaving: "Required types text two")
        on("Required types checkbox one"); next(true, "rt-1 after Back from answered rt-2")
        tapForward()
        on("Required types text two"); next(true, "rt-2 answered, forward again")
        clearText(); hideKeyboard(); next(false, "rt-2 cleared")
        tapSurveyBack(leaving: "Required types text two")
        on("Required types checkbox one"); next(true, "rt-1 after Back from cleared rt-2")
        tapForward()
        on("Required types text two"); next(false, "rt-2 cleared, forward again")
        typeText("abc"); hideKeyboard(); next(true, "rt-2 retyped")
        tapForward()
        on("Required types numeric three"); next(false, "rt-3 start")
        tapSurveyBack(leaving: "Required types numeric three")
        on("Required types text two"); next(true, "rt-2 after Back from rt-3")
        tapForward()
        on("Required types numeric three"); next(false, "rt-3 again")
    }

    /// GH53 numeric text (number pad): type, Done, clear, Back/forward; Next must follow the number.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredNumericAnswerClearAndBack_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_types"])
        openSurvey("required_back_types")
        on("Required types checkbox one")
        app.staticTexts["Apple"].tap(); tapForward()
        on("Required types text two"); typeText("hi"); hideKeyboard(); next(true, "rt-2 typed"); tapForward()
        on("Required types numeric three"); next(false, "rt-3 start")
        typeText("7"); print("UITEST rt-3 keyboard up, Next tappable: \(isTappable(forwardButton(app)))")
        hideKeyboard(); next(true, "rt-3 typed")
        tapSurveyBack(leaving: "Required types numeric three")
        on("Required types text two"); next(true, "rt-2 after Back from answered rt-3")
        tapForward()
        on("Required types numeric three"); next(true, "rt-3 answered, forward again")
        clearText(); hideKeyboard(); next(false, "rt-3 cleared")
        tapSurveyBack(leaving: "Required types numeric three")
        on("Required types text two"); next(true, "rt-2 after Back from cleared rt-3")
        tapForward()
        on("Required types numeric three"); next(false, "rt-3 cleared, forward again")
        typeText("4"); hideKeyboard(); next(true, "rt-3 retyped")
        tapForward()
        on("Required types radio four"); next(false, "rt-4 start")
        tapSurveyBack(leaving: "Required types radio four")
        on("Required types numeric three"); next(true, "rt-3 after Back from rt-4")
        tapSurveyBack(leaving: "Required types numeric three")
        on("Required types text two"); next(true, "rt-2 after second Back")
        tapSurveyBack(leaving: "Required types text two")
        on("Required types checkbox one"); next(true, "rt-1 after third Back")
        tapForward(); on("Required types text two"); next(true, "rt-2 forward")
        tapForward(); on("Required types numeric three"); next(true, "rt-3 forward")
        tapForward(); on("Required types radio four"); next(false, "rt-4 again")
        app.staticTexts["Gamma"].tap(); next(true, "rt-4 answered")
        tapForward()
        on("End of required types survey.")
    }

    /// GH53 date, time and date_time: the pickers start on a default value that ResearchKit reports as an answer,
    /// so Next is on screen at once (current behavior); it must stay there on every Back/forward visit, and the
    /// unanswered radio after them must still hide it. No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit
    /// bound and not factored for tests.
    func testRequiredDateTimeQuestionsBackPaths_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_dates"])
        openSurvey("required_back_dates")
        on("Required dates date one"); next(true, "rd-1 start (default date counts as answer)")
        tapForward()
        on("Required dates time two"); next(true, "rd-2 start")
        tapForward()
        on("Required dates date time three"); next(true, "rd-3 start")
        tapForward()
        on("Required dates radio four"); next(false, "rd-4 start")
        tapSurveyBack(leaving: "Required dates radio four")
        on("Required dates date time three"); next(true, "rd-3 after Back from rd-4")
        tapSurveyBack(leaving: "Required dates date time three")
        on("Required dates time two"); next(true, "rd-2 after Back")
        tapSurveyBack(leaving: "Required dates time two")
        on("Required dates date one"); next(true, "rd-1 after Back")
        tapForward(); on("Required dates time two"); next(true, "rd-2 forward")
        tapForward(); on("Required dates date time three"); next(true, "rd-3 forward")
        tapForward(); on("Required dates radio four"); next(false, "rd-4 again")
        app.staticTexts["Gamma"].tap(); next(true, "rd-4 answered")
        tapSurveyBack(leaving: "Required dates radio four")
        on("Required dates date time three"); next(true, "rd-3 after Back from answered rd-4")
        tapForward()
        on("Required dates radio four"); next(true, "rd-4 answered, forward again")
        tapForward()
        on("End of required dates survey.")
    }

    /// GH53 survey kind: a survey that is NOT always available (timings set), opened from its ActiveSurvey with a
    /// notification id as after a push. Same Back/forward paths as the always-available fixture.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredBackPathsInTimedSurvey_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_timed"], activeSurveyKeys: ["required_back_timed"],
                     notificationIds: ["required_back_timed": "uitest-notification-53"])
        openSurvey("required_back_timed")
        on("Required timed radio one"); next(false, "rm-1 start")
        app.staticTexts["Alpha"].tap(); next(true, "rm-1 answered")
        tapForward()
        on("Required timed slider two"); next(false, "rm-2 start")
        tapSurveyBack(leaving: "Required timed slider two")
        on("Required timed radio one"); next(true, "rm-1 after Back from rm-2")
        tapForward()
        on("Required timed slider two"); next(false, "rm-2 again")
        setSlider(app.sliders.firstMatch, value: 3); next(true, "rm-2 answered")
        tapForward()
        on("Required timed radio three"); next(false, "rm-3 start")
        tapSurveyBack(leaving: "Required timed radio three")
        on("Required timed slider two"); next(true, "rm-2 after Back from rm-3")
        tapSurveyBack(leaving: "Required timed slider two")
        on("Required timed radio one"); next(true, "rm-1 after second Back")
        tapForward()
        on("Required timed slider two"); next(true, "rm-2 forward again")
        tapForward()
        on("Required timed radio three"); next(false, "rm-3 again")
        app.staticTexts["Gamma"].tap(); next(true, "rm-3 answered")
        tapForward()
        on("End of required timed survey.")
    }

    /// GH53 reopen: leave a required survey half done (Q1 answered, Q2 unanswered, Cancel), reopen (restore from
    /// rkAnswers) and walk Back/forward; Next must follow the answered state on every question.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredReopenHalfDoneSurveyKeepsNext_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_timed"], activeSurveyKeys: ["required_back_timed"])
        openSurvey("required_back_timed")
        on("Required timed radio one")
        app.staticTexts["Alpha"].tap()
        tapForward()
        on("Required timed slider two"); next(false, "rm-2 before leaving")
        let cancel = app.buttons["Cancel"]
        AssertTrue(cancel.waitForExistence(timeout: 5), "no Cancel button")
        cancel.tap()
        AssertTrue(cancel.waitUntilGone(timeout: 10), "survey did not close")
        openSurvey("required_back_timed")
        on("Required timed slider two"); next(false, "rm-2 after reopen")
        tapSurveyBack(leaving: "Required timed slider two")
        on("Required timed radio one"); next(true, "rm-1 after reopen and Back")
        tapForward()
        on("Required timed slider two"); next(false, "rm-2 forward after reopen")
        setSlider(app.sliders.firstMatch, value: 4); next(true, "rm-2 answered after reopen")
        tapForward()
        on("Required timed radio three"); next(false, "rm-3 after reopen")
        tapSurveyBack(leaving: "Required timed radio three")
        on("Required timed slider two"); next(true, "rm-2 after Back from rm-3")
        tapSurveyBack(leaving: "Required timed slider two")
        on("Required timed radio one"); next(true, "rm-1 after second Back")
        tapForward(); on("Required timed slider two"); next(true, "rm-2 forward")
        tapForward(); on("Required timed radio three"); next(false, "rm-3 again")
        app.staticTexts["Delta"].tap(); next(true, "rm-3 answered")
        tapForward()
        on("End of required timed survey.")
    }

    /// GH53 reopen on an answered question: leave on an answered Q2 (Next visible), reopen, Next must still be there.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredReopenOnAnsweredQuestionKeepsNext_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_timed"], activeSurveyKeys: ["required_back_timed"])
        openSurvey("required_back_timed")
        on("Required timed radio one")
        app.staticTexts["Beta"].tap()
        tapForward()
        on("Required timed slider two")
        setSlider(app.sliders.firstMatch, value: 2); next(true, "rm-2 answered before leaving")
        let cancel = app.buttons["Cancel"]
        AssertTrue(cancel.waitForExistence(timeout: 5), "no Cancel button")
        cancel.tap()
        AssertTrue(cancel.waitUntilGone(timeout: 10), "survey did not close")
        openSurvey("required_back_timed")
        on("Required timed slider two"); next(true, "rm-2 answered, after reopen")
        tapForward()
        on("Required timed radio three"); next(false, "rm-3 after reopen")
        tapSurveyBack(leaving: "Required timed radio three")
        on("Required timed slider two"); next(true, "rm-2 after Back")
        tapSurveyBack(leaving: "Required timed slider two")
        on("Required timed radio one"); next(true, "rm-1 after Back")
    }

    // Cancelled back swipe (GH53 family): the question stays on screen, the previous step's controller was built
    // and dropped. On an unanswered required question that leaves Next dead once the question is answered
    // (reproduced on the iOS 26.5 simulator, 2026-12-01); optional questions and answered ones are fine.
    // Suspected cause (not changed here): the presenter's stashed continue buttons (`the_continue_button`) are
    // refilled by the dropped previous controller and handed to the current one.

    /// GH53 swipe-back, cancelled on an unanswered required slider: after answering, Next shows but a tap does
    /// nothing. Pinned with XCTExpectFailure (turns red once fixed). Also logs whether Back and forward recovers.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredSliderCancelledSwipeBackThenAnswerNextWorks_GH53() {
        continueAfterFailure = true  // the recovery log below runs after the expected failure
        launchSeeded(surveys: ["required_back_paths"])
        openSurvey("required_back_paths")
        on("Required back radio one")
        app.staticTexts["Alpha"].tap(); tapForward()
        on("Required back slider two"); next(false, "rb-2 start")
        swipeBackFromEdge(fraction: 0.15)
        on("Required back slider two"); next(false, "rb-2 after cancelled swipe, unanswered")
        setSlider(app.sliders.firstMatch, value: 3); next(true, "rb-2 answered")
        tapForward()
        XCTExpectFailure("GH53: Next is dead after a cancelled back swipe on an unanswered required question") {
            AssertTrue(app.staticTexts["Required back radio three"].waitForExistence(timeout: 6),
                       "GH53: Next did not advance after a cancelled back swipe")
        }
        print("UITEST GH53 recovery: still on rb-2 \(app.staticTexts["Required back slider two"].exists)")
        let back = app.buttons["BackButton"]  // its label turns into the previous title ("1 of 5") after the swipe
        if back.exists {
            back.tap()
            print("UITEST GH53 recovery: Back reached rb-1 \(app.staticTexts["Required back radio one"].waitForExistence(timeout: 5))")
            tapForward()
            print("UITEST GH53 recovery: forward reached rb-2 \(app.staticTexts["Required back slider two"].waitForExistence(timeout: 5))")
            tapForward()
            print("UITEST GH53 recovery: Next on new rb-2 reached rb-3 \(app.staticTexts["Required back radio three"].waitForExistence(timeout: 5))")
        }
    }

    /// GH53 swipe-back, cancelled on an unanswered required radio: same as the slider case, radio answer.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredRadioCancelledSwipeBackThenAnswerNextWorks_GH53() {
        launchSeeded(surveys: ["required_questions"])
        openSurvey("required_questions")
        on("Required question one")
        app.staticTexts["Apple"].tap(); tapForward()
        on("Required question two"); next(false, "rq-2 start")
        swipeBackFromEdge(fraction: 0.15)
        on("Required question two"); next(false, "rq-2 after cancelled swipe, unanswered")
        app.staticTexts["Cherry"].tap(); next(true, "rq-2 answered")
        tapForward()
        XCTExpectFailure("GH53: Next is dead after a cancelled back swipe on an unanswered required question") {
            AssertTrue(app.staticTexts["End of required survey."].waitForExistence(timeout: 6),
                       "GH53: Next did not advance after a cancelled back swipe")
        }
    }

    /// GH53 swipe-back, cancelled on an ANSWERED required question: Next keeps working, on slider and radio.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredCancelledSwipeBackOnAnsweredQuestionKeepsNext_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_paths"])
        openSurvey("required_back_paths")
        on("Required back radio one")
        app.staticTexts["Alpha"].tap(); tapForward()
        on("Required back slider two")
        setSlider(app.sliders.firstMatch, value: 3); next(true, "rb-2 answered")
        swipeBackFromEdge(fraction: 0.15)
        on("Required back slider two"); next(true, "rb-2 after cancelled swipe, answered")
        tapForward()
        on("Required back radio three"); next(false, "rb-3 start")
        app.staticTexts["Gamma"].tap(); next(true, "rb-3 answered")
        swipeBackFromEdge(fraction: 0.15)
        on("Required back radio three"); next(true, "rb-3 after cancelled swipe, answered")
        tapForward()
        on("Required back slider four"); next(false, "rb-4 start")
    }

    /// GH53 control: the same cancelled swipe on an optional slider; answering then Next advances.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testOptionalSliderCancelledSwipeBackThenAnswerAdvances_GH53() {
        launchSeeded(surveys: ["optional_back_slider"])
        openSurvey("optional_back_slider")
        on("Optional slider radio one")
        app.staticTexts["Alpha"].tap(); tapForward()
        on("Optional slider two")
        swipeBackFromEdge(fraction: 0.15)
        on("Optional slider two")
        setSlider(app.sliders.firstMatch, value: 3)
        tapForward()
        on("End of optional slider survey.")
    }

    /// GH53 swipe-back, completed: full left-edge swipe from an unanswered required question to an answered one
    /// (slider and radio), then forward again; Next must follow the answered state.
    /// No unit test: `TrackingSurveyPresenter` is UIKit/ResearchKit bound and not factored for tests.
    func testRequiredCompletedSwipeBackKeepsNext_GH53() {
        continueAfterFailure = true
        launchSeeded(surveys: ["required_back_paths"])
        openSurvey("required_back_paths")
        on("Required back radio one")
        app.staticTexts["Alpha"].tap(); tapForward()
        on("Required back slider two"); next(false, "rb-2 start")
        swipeBackFromEdge(fraction: 0.8)
        AssertTrue(app.staticTexts["Required back slider two"].waitUntilGone(timeout: 10), "swipe did not leave rb-2")
        on("Required back radio one"); next(true, "rb-1 after swipe-back")
        tapForward()
        on("Required back slider two"); next(false, "rb-2 forward after swipe-back")
        setSlider(app.sliders.firstMatch, value: 3); next(true, "rb-2 answered")
        tapForward()
        on("Required back radio three"); next(false, "rb-3 start")
        swipeBackFromEdge(fraction: 0.8)
        AssertTrue(app.staticTexts["Required back radio three"].waitUntilGone(timeout: 10), "swipe did not leave rb-3")
        on("Required back slider two"); next(true, "rb-2 after swipe-back from rb-3")
        tapForward()
        on("Required back radio three"); next(false, "rb-3 forward after swipe-back")
    }

    /// left-edge drag as the interactive pop gesture; held at the end so a short drag is released at rest and cancels
    private func swipeBackFromEdge(fraction: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.6)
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

    // MARK: - GH53 helpers

    private func on(_ text: String, line: UInt = #line) {
        AssertTrue(app.staticTexts[text].waitForExistence(timeout: 10), "\(text) not shown; screen:\n\(app.debugDescription)", line: line)
    }

    private func next(_ shown: Bool, _ place: String, line: UInt = #line) {
        if shown {
            AssertTrue(forwardButton(app).waitForExistence(timeout: 5) && isTappable(forwardButton(app)),
                       "GH53 \(place): no Next", line: line)
        } else {
            AssertFalse(isTappable(forwardButton(app)), "GH53 \(place): Next shown unanswered", line: line)
        }
    }

    private var textInput: XCUIElement {
        app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
    }

    private func typeText(_ text: String) {
        textInput.tap()
        textInput.typeText(text)
    }

    private func clearText() {
        textInput.tap()
        let length = (textInput.value as? String)?.count ?? 0
        textInput.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length))
    }

    /// ResearchKit puts a Done toolbar above the keyboard (also on the number pad)
    private func hideKeyboard() {
        let done = app.toolbars["Toolbar"].buttons["Done"]
        if done.waitForExistence(timeout: 2) {
            done.tap()
        }
    }
}
