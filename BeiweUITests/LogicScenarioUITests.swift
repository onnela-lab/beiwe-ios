import XCTest

/// a hidden view can stay in the accessibility tree, so "exists" alone does not mean on screen
private func isTappable(_ element: XCUIElement) -> Bool {
    element.exists && element.isHittable
}

/// the paths of one SV1 scenario id that the UI runs ("ui": true), sorted by name
private func logicUIPaths(_ code: String) -> [(name: String, scenario: [String: Any])] {
    Fixtures.logicFamilies.flatMap { ($0["scenarios"] as! [String: [String: Any]]).map { (name: $0.key, scenario: $0.value) } }
        .filter { $0.scenario["scenario"] as? String == code && $0.scenario["ui"] as? Bool == true }
        .sorted { $0.name < $1.name }
}

extension SeededSurveyTestCase {
    /// Runs every UI path of one scenario id on a single launch: the surveys are always available, so the survey is
    /// listed again after each submit. Checks the final path exactly (as a set for a randomized survey).
    func runLogicScenario(_ code: String, file: StaticString = #filePath, line: UInt = #line) {
        let paths = logicUIPaths(code)
        AssertFalse(paths.isEmpty, "no UI paths for \(code)", file: file, line: line)
        let surveyKey = paths[0].scenario["survey"] as! String
        let survey = Fixtures.survey(surveyKey)
        let randomized = (survey["settings"] as? [String: Any])?["randomize"] as? Bool ?? false
        launchSeeded(surveys: [surveyKey])
        for (name, scenario) in paths {
            AssertEqual(scenario["survey"] as? String, surveyKey, "\(name): one survey per scenario id", file: file, line: line)
            openSurvey(surveyKey, file: file, line: line)
            let seen = walkSurvey(surveyKey, answers: scenario["answers"] as! [String: [String: Any]],
                                  script: scenario["script"] as? [[String: Any]] ?? [], file: file, line: line)
            let shown = scenario["shown"] as! [String]
            if randomized {
                AssertEqual(Set(seen), Set(shown), name, file: file, line: line)
            } else {
                AssertEqual(seen, shown, name, file: file, line: line)
            }
            finishSurvey(file: file, line: line)
        }
    }
}

/// Synthetic display-logic scenarios (SV1) walked in the real survey screen. Inputs and expectations live in
/// Fixtures/logic_*.json; tests/ (LogicScenarioTests) walks the same paths against the display-logic code.
final class LogicScenarioUITests: SeededSurveyTestCase {

    // S1: the dump's two-slider truth table; and, or, not-and, not-or each show on exactly their paths
    func testSliderPairAndOrNotTruthTable_S1() { runLogicScenario("S1") }

    // S2: numeric bands are inclusive; 50 is inside, 101 just outside
    func testNumericBandIncludesBothEnds_S2() { runLogicScenario("S2") }

    // S3: or of equals on one radio is the most common compound in real surveys
    func testRadioOrOfEqualsShowsForEitherOption_S3() { runLogicScenario("S3") }

    // S4: ordered thresholds on radio indices; option 0 is a real answer, not "unanswered"
    func testRadioThresholdsTreatOptionZeroAsAnAnswer_S4() { runLogicScenario("S4") }

    // S5: an and over three sliders fails when any one slider is short
    func testThreeSliderAndNeedsEverySlider_S5() { runLogicScenario("S5") }

    // S6: a checkbox and needs both ticks; checkbox and radio mix in one and
    func testCheckboxAndNeedsBothTicks_S6() { runLogicScenario("S6") }

    // S7: a hidden link in a chain hides everything after it
    func testHidingOneChainLinkHidesTheRest_S7() { runLogicScenario("S7") }

    // S8: not over a hidden question is true, so the not-question shows
    func testNotOverHiddenQuestionIsTrue_S8() { runLogicScenario("S8") }

    // S9: complementary branches show exactly one per path
    func testPartitionShowsExactlyOneBranch_S9() { runLogicScenario("S9") }

    // S11: an and over a numeric answer and a slider
    func testNumberAndSliderAndNeedsBoth_S11() { runLogicScenario("S11") }

    // S13: conditions no answer can meet hide the question and the survey still finishes
    func testUnreachableConditionsHide_S13() { runLogicScenario("S13") }

    // S14: required questions with logic: hidden, the survey still completes; shown, Next appears only once
    // answered, also on a required question right after a hidden one (the stashed Next button must come back)
    func testRequiredQuestionsWithLogicGateNext_S14() {
        let paths = logicUIPaths("S14")
        let surveyKey = paths[0].scenario["survey"] as! String
        let content = Fixtures.survey(surveyKey)["content"] as! [[String: Any]]
        let forward = app.buttons.matching(NSPredicate(format: "label IN %@", UIText.forward)).firstMatch
        launchSeeded(surveys: [surveyKey])
        for (name, scenario) in paths {
            openSurvey(surveyKey)
            let answers = scenario["answers"] as! [String: [String: Any]]
            var previous: String?
            for id in scenario["shown"] as! [String] {
                let question = content.first { $0["question_id"] as? String == id }!
                let text = question["question_text"] as! String
                AssertTrue(app.staticTexts[text].waitForExistence(timeout: 10), "\(name): \(id) not shown; screen:\n\(app.debugDescription)")
                if let previous = previous {  // the page before must be gone, or its Next could be the one checked
                    AssertTrue(app.staticTexts[previous].waitUntilGone(timeout: 10), "\(name): page before \(id) still on screen")
                }
                previous = text
                let required = question["required"] as? Bool ?? false
                if required {
                    AssertFalse(isTappable(forward), "\(name): Next on required \(id) before an answer")
                }
                if let answer = answers[id] {
                    self.answer(answer)
                }
                if required {
                    AssertTrue(forward.waitForExistence(timeout: 5) && isTappable(forward),
                               "\(name): no Next on required \(id) after answering; screen:\n\(app.debugDescription)")
                }
                tapForward()
            }
            AssertTrue(app.staticTexts[UIText.submitted].waitForExistence(timeout: 10), "\(name): survey did not reach Submit")
            finishSurvey()
        }
    }

    // G1: != on radio, checkbox ("not in"), slider and numeric free response
    func testNotEqualIsNotInForCheckboxAndWorksOnEveryType_G1() { runLogicScenario("G1") }

    // G2: Skip on radio and numeric, an untouched slider and a cleared checkbox all leave the target unanswered:
    // every comparison on it fails and not over it is true
    func testUnansweredTargetsFailComparisonsAndPassNot_G2() { runLogicScenario("G2") }

    // G3 / AD1: after Back and a changed answer the now-hidden question's old answer no longer counts
    // (Android still shows G3 Q3 here, AD1)
    func testBackAndChangeUsesOnlyCurrentPathAnswers_AD1_G3() { runLogicScenario("G3") }

    // G6: a typed decimal 2.5 compares exactly (>=, == shown; < hidden), no BS15 truncation on numeric answers
    func testNumericDecimalAnswerComparesExactly_G6() { runLogicScenario("G6") }

    // G7: a -5..5 slider at its minimum -5 matches < 0 and == -5
    func testNegativeSliderValueCompares_G7() { runLogicScenario("G7") }

    // G8: checkbox > 1 and < 1 both match ticks {0, 2}: any ticked option can satisfy a comparison
    func testCheckboxOrderedComparisonsMatchAnyTick_G8() { runLogicScenario("G8") }

    // G11: a randomized survey runs no display logic, so questions whose logic would fail still show
    func testRandomizedSurveyIgnoresDisplayLogic_G11() { runLogicScenario("G11") }

    // G12: every later question hidden, or only the last one: the survey goes straight to Submit and closes
    func testHiddenLastQuestionsGoStraightToSubmit_G12() { runLogicScenario("G12") }
}
