import XCTest
import BeiweCore
import SurveyQuestionDisplayLogic

// MARK: helpers

/// one answer path from a logic_*.json family, with its survey's questions
private struct LogicPath {
    let name: String
    let questions: [[String: Any]]
    let scenario: [String: Any]
}

private struct ScriptMismatch: Error, CustomStringConvertible {
    let description: String
}

private func logicPaths(_ code: String) -> [LogicPath] {
    var paths = [LogicPath]()
    for family in Fixtures.logicScenarioFamilies {
        let surveys = family["surveys"] as! [String: [String: Any]]
        for (name, scenario) in family["scenarios"] as! [String: [String: Any]]
        where scenario["scenario"] as? String == code && scenario["unit"] as? Bool == true {
            let survey = surveys[scenario["survey"] as! String]!
            paths.append(LogicPath(name: name, questions: survey["content"] as! [[String: Any]], scenario: scenario))
        }
    }
    return paths.sorted { $0.name < $1.name }
}

private func sliderValue(_ question: [String: Any], _ answer: [String: Any]) -> Int {
    if let value = answer["value"] as? Int {
        return value
    }
    let low = Int(question["min"] as! String)!, high = Int(question["max"] as! String)!
    return low + Int((answer["position"] as! Double * Double(high - low)).rounded())
}

/// ResearchKit's result for a step on the path; no answer = skipped or untouched (ResearchKit stores a nil answer)
private func stepResult(_ question: [String: Any], _ answer: [String: Any]?) -> ORKStepResult {
    let type = question["question_type"] as! String
    switch type {
    case "radio_button", "checkbox":
        guard let answer = answer, answer["type"] as? String == "choice" else {
            return ORKStepResult(results: [ORKChoiceQuestionResult(choiceAnswers: nil)])
        }
        let labels = (question["answers"] as! [[String: Any]]).map { $0["text"] as! String }
        var picked = [Int]()
        for label in answer["values"] as! [String] {
            let index = labels.firstIndex(of: label)!
            if type == "radio_button" {
                picked = [index]
            } else if let at = picked.firstIndex(of: index) {
                picked.remove(at: at)  // a second tap clears the box
            } else {
                picked.append(index)
            }
        }
        return ORKStepResult(results: [ORKChoiceQuestionResult(choiceAnswers: picked.map { $0 as NSNumber })])
    case "slider":
        guard let answer = answer, answer["type"] as? String == "slider" else {
            return ORKStepResult(results: [ORKScaleQuestionResult(scaleAnswer: nil)])
        }
        return ORKStepResult(results: [ORKScaleQuestionResult(scaleAnswer: sliderValue(question, answer) as NSNumber)])
    case "free_response":
        let text = answer?["type"] as? String == "text" ? answer?["value"] as? String : nil
        if question["text_field_type"] as? String == "NUMERIC" {  // ORKNumericQuestionResult: answer is an NSNumber
            return ORKStepResult(results: [ORKQuestionResult(answer: text.flatMap { Double($0) }.map { $0 as NSNumber })])
        }
        return ORKStepResult(results: [ORKQuestionResult(answer: text)])
    default:  // info_text_box is an instruction step: a result with no answer in it
        return ORKStepResult(results: [])
    }
}

/// Walks a path the way TrackingSurveyPresenter sets up ResearchKit: the first question always shows (BS22 fix), a
/// later one shows when its display_if passes against the steps on the current path only; Back drops the step from
/// the path, and an answer stays with its step (ResearchKit restores it on revisit). Randomized surveys are UI-only.
private func walk(_ path: LogicPath) throws -> [String] {
    let questions = path.questions
    let ids = questions.map { $0["question_id"] as! String }
    let forward = path.scenario["answers"] as! [String: [String: Any]]
    var script = path.scenario["script"] as? [[String: Any]] ?? []
    var answers = [String: [String: Any]]()
    var onPath = [0]

    func taskResult() -> ORKTaskResult {
        var results = [String: ORKStepResult]()
        for i in onPath {
            results[ids[i]] = stepResult(questions[i], answers[ids[i]])
        }
        return ORKTaskResult(stepResults: results)
    }
    func next(after i: Int) -> Int? {
        for j in (i + 1) ..< questions.count {
            guard let displayIf = questions[j]["display_if"] as? [String: AnyObject] else { return j }
            if shouldQuestionDisplay(displayIf, taskResult()) { return j }
        }
        return nil  // the finished step
    }

    for _ in 0 ..< 10 * questions.count {
        let current = onPath.last!
        let id = ids[current]
        var answer = forward[id]
        if let step = script.first {
            guard step["on"] as? String == id else {
                throw ScriptMismatch(description: "\(path.name): script expects \(step["on"]!), walk is on \(id)")
            }
            script.removeFirst()
            if step["action"] as? String == "back" {
                onPath.removeLast()
                continue
            }
            answer = step["answer"] as? [String: Any]
        }
        if let answer = answer {
            answers[id] = answer["type"] as? String == "skip" ? nil : answer
        }
        guard let following = next(after: current) else {
            if !script.isEmpty {
                throw ScriptMismatch(description: "\(path.name): reached the end with script left: \(script)")
            }
            return onPath.map { ids[$0] }
        }
        onPath.append(following)
    }
    throw ScriptMismatch(description: "\(path.name): walk did not end")
}

/// every unit path of one scenario id lands on exactly its expected question list
private func checkLogicScenario(_ code: String, file: StaticString = #filePath, line: UInt = #line) {
    let paths = logicPaths(code)
    AssertFalse(paths.isEmpty, "no unit paths for \(code)", file: file, line: line)
    for path in paths {
        do {
            AssertEqual(try walk(path), path.scenario["shown"] as! [String], path.name, file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }
}

/// Synthetic display-logic scenarios (SV1): the patterns real surveys use plus the gaps they leave. Inputs and
/// expectations live in BeiweUITests/Fixtures/logic_*.json, the same paths the UI tests walk.
class LogicScenarioTests: UnbufferedTestCase {

    // a scenario must list every question as shown or hidden, or a fixture edit could drop a check unnoticed
    func testScenarioFixturesListEveryQuestionOnce() {
        var codes = Set<String>()
        for family in Fixtures.logicScenarioFamilies {
            let surveys = family["surveys"] as! [String: [String: Any]]
            for (name, scenario) in family["scenarios"] as! [String: [String: Any]] {
                codes.insert(scenario["scenario"] as! String)
                let survey = surveys[scenario["survey"] as! String]!
                let ids = (survey["content"] as! [[String: Any]]).map { $0["question_id"] as! String }
                let listed = (scenario["shown"] as! [String]) + (scenario["hidden"] as! [String])
                AssertEqual(listed.sorted(), ids.sorted(), name)
            }
        }
        // G10 (slider decimal bounds) is a rendering check: SurveyUITests.testDecimalSliderBoundsShowOneToFive
        let plan = (1 ... 15).map { "S\($0)" } + (1 ... 13).filter { $0 != 10 }.map { "G\($0)" }
        AssertEqual(codes, Set(plan))
    }

    // S1: the dump's two-slider truth table; and, or, not-and, not-or each show on exactly their paths
    func testSliderPairAndOrNotTruthTable_S1() { checkLogicScenario("S1") }

    // S2: numeric bands are inclusive at both ends; 49 and 101 sit just outside
    func testNumericBandIncludesBothEnds_S2() { checkLogicScenario("S2") }

    // S3: or of equals on one radio is the most common compound in real surveys
    func testRadioOrOfEqualsShowsForEitherOption_S3() { checkLogicScenario("S3") }

    // S4: ordered thresholds on radio indices are the most common comparisons; index 0 is a real answer
    func testRadioThresholdsTreatOptionZeroAsAnAnswer_S4() { checkLogicScenario("S4") }

    // S5: an and over three sliders fails when any one slider is short
    func testThreeSliderAndNeedsEverySlider_S5() { checkLogicScenario("S5") }

    // S6: a checkbox and needs both ticks; checkbox and radio mix in one and
    func testCheckboxAndNeedsBothTicks_S6() { checkLogicScenario("S6") }

    // S7: chains of up to four questions exist; a hidden link must hide everything after it
    func testHidingOneChainLinkHidesTheRest_S7() { checkLogicScenario("S7") }

    // S8: not over a hidden question is true on both apps, and real surveys rely on it
    func testNotOverHiddenQuestionIsTrue_S8() { checkLogicScenario("S8") }

    // S9: complementary branches X / not X and Y / not X and not Y must show exactly one, also with Y skipped
    func testPartitionShowsExactlyOneBranch_S9() { checkLogicScenario("S9") }

    // S10: a five-deep or chain under an and still matches at its innermost one-child or
    func testDeepNestedOrMatchesAtAnyDepth_S10() { checkLogicScenario("S10") }

    // S11: an and over a numeric answer (double compare) and a slider (int compare)
    func testNumberAndSliderAndNeedsBoth_S11() { checkLogicScenario("S11") }

    // S12: one-child and / or appear in real surveys and must act as the child, also under not
    func testSingleChildAndOrBehaveAsTheChild_S12() { checkLogicScenario("S12") }

    // S13: conditions no answer can meet (option past the last, value past the slider end) hide without error
    func testUnreachableConditionsHide_S13() { checkLogicScenario("S13") }

    // S14: required questions with logic follow the same show / hide rules (Next gating is UI-only)
    func testRequiredQuestionLogicHidesAndShows_S14() { checkLogicScenario("S14") }

    // S15: malformed legacy logic (two keys, empty value, dict payload) shows the question instead of hiding it
    func testMalformedLogicShowsQuestion_S15() { checkLogicScenario("S15") }

    // G1: != means "not in" for a checkbox and is false for an unanswered target
    func testNotEqualIsNotInAndFalseWhenUnanswered_G1() { checkLogicScenario("G1") }

    // G2: skipped, untouched or cleared targets fail every comparison, and not over them is true
    func testUnansweredTargetsFailComparisonsAndPassNot_G2() { checkLogicScenario("G2") }

    // G3 / AD1: after Back and a changed answer only the current path counts (Android keeps the stale answer)
    func testBackAndChangeUsesOnlyCurrentPathAnswers_AD1_G3() { checkLogicScenario("G3") }

    // G4 / BS22: the first question shows even when its own logic fails; the same logic later still hides
    func testFirstQuestionShowsDespiteOwnLogic_G4() { checkLogicScenario("G4") }

    // G5: off-by-one guard, every operator at value - 1, value and value + 1 for a slider and a radio
    func testEveryOperatorAtValueBoundaries_G5() { checkLogicScenario("G5") }

    // G6: numeric free response compares decimals exactly (unlike BS15 choice / slider truncation)
    func testNumericDecimalAnswerComparesExactly_G6() { checkLogicScenario("G6") }

    // G7: negative slider scales exist in real surveys; negative values compare correctly
    func testNegativeSliderAndNumberCompare_G7() { checkLogicScenario("G7") }

    // G8: ordered comparisons on a checkbox match if any ticked option matches
    func testCheckboxOrderedComparisonsMatchAnyTick_G8() { checkLogicScenario("G8") }

    // G9 / BS23: numeric-string comparison values ("3") compare like numbers on radio indices too
    func testNumericStringValuesCompareAsNumbers_G9() { checkLogicScenario("G9") }

    // G12: with every later question hidden, or the last one, the survey goes straight to Submit
    func testHiddenLastQuestionsGoStraightToSubmit_G12() { checkLogicScenario("G12") }

    // G13: the backend accepts self-reference; such a question has no answer yet, so it hides
    func testSelfReferenceHidesQuestion_G13() { checkLogicScenario("G13") }
}
