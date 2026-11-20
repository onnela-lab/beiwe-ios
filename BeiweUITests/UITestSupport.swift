import XCTest

/// JSON fixtures in the bundle's Fixtures folder. Kept as data so the scenarios outlive this XCUITest code.
enum Fixtures {
    static func json(_ name: String) -> Any {
        let bundle = Bundle(for: SeededSurveyTestCase.self)
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            fatalError("missing or bad fixture \(name).json")
        }
        return obj
    }

    static func survey(_ key: String) -> [String: Any] {
        guard let s = (json("surveys") as! [String: Any])[key] as? [String: Any] else {
            fatalError("no survey '\(key)' in surveys.json")
        }
        return s
    }

    static func scenario(_ key: String) -> [String: Any] {
        guard let s = (json("scenarios") as! [String: Any])[key] as? [String: Any] else {
            fatalError("no scenario '\(key)' in scenarios.json")
        }
        return s
    }

    /// question_id -> question_text, in survey order
    static func prompts(_ survey: [String: Any]) -> [(id: String, text: String)] {
        (survey["content"] as! [[String: Any]]).map { ($0["question_id"] as! String, $0["question_text"] as! String) }
    }
}

/// App strings the tests key on (English, Localizable.xcstrings + ResearchKit).
enum UIText {
    static let surveyPrefix = "Survey - "  // survey_type_tracking + " - " + name, SurveyCell
    static let audioSurveyPrefix = "Audio Survey - "  // survey_type_audio + " - " + name
    // audio_survey_default_prompt (value: fallback in AudioQuestionViewController, same as Android)
    static let audioDefaultPrompt = "We would like to know how your day is going.  When you are ready, please press \"Record\" and speak for about 2 minutes.  Press \"Stop\" when you are finished. The recording will stop automatically after 4 minutes. Remember, researchers will not review and analyze your data until the end of the study."
    static let submitted = "Survey Submitted"  // survey_completed, title of the "finished" step
    static let forward = ["Submit Survey", "Next", "Continue", "Get Started"]
    static let done = "Done"
}

class SeededSurveyTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // the runner pre-grants location; this catches anything else (fires on the next interaction)
        addUIInterruptionMonitor(withDescription: "system alert") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    /// Launches with a fresh database holding one consented, logged-in study with exactly these surveys.
    /// activeSurveyKeys also get an ActiveSurvey, which a plain (not always-available, not trigger) survey
    /// otherwise only gets from a push notification.
    func launchSeeded(surveys keys: [String], activeSurveyKeys: [String] = []) {
        var active: [String: Any] = [:]
        for key in activeSurveyKeys {
            let s = Fixtures.survey(key)
            active[s["_id"] as! String] = ["survey": s, "is_complete": false]
        }
        let study: [String: Any] = [
            "patientId": "uitest01",
            "participantConsented": true,
            "customApiUrl": "https://127.0.0.1:9",  // refused at once: uploads and survey checks fail fast
            "studySettings": Fixtures.json("study_settings"),
            "surveys": keys.map(Fixtures.survey),
            "active_surveys": active,
        ]
        let data = try! JSONSerialization.data(withJSONObject: study)
        app.launchEnvironment["BEIWE_UITEST_STUDY_JSON"] = String(data: data, encoding: .utf8)!
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    func surveyCell(_ surveyKey: String) -> XCUIElement {
        let survey = Fixtures.survey(surveyKey)
        let prefix = survey["survey_type"] as? String == "audio_survey" ? UIText.audioSurveyPrefix : UIText.surveyPrefix
        return app.staticTexts[prefix + (survey["name"] as! String)]
    }

    func openSurvey(_ surveyKey: String, file: StaticString = #filePath, line: UInt = #line) {
        let cell = surveyCell(surveyKey)
        XCTAssertTrue(cell.waitForExistence(timeout: 20), "survey not on main screen: \(surveyKey)", file: file, line: line)
        cell.tap()
    }

    /// Walks forward through the open survey to the finished step, answering as told.
    /// Returns the question ids presented, in order.
    func walkSurvey(_ surveyKey: String, answers: [String: [String: Any]],
                    file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let survey = Fixtures.survey(surveyKey)
        let randomized = (survey["settings"] as? [String: Any])?["randomize"] as? Bool ?? false
        let prompts = Fixtures.prompts(survey)
        var seen: [String] = []
        var index = -1  // position in prompts of the step on screen
        for _ in 0 ... prompts.count {
            // forward only: the next step is a later prompt or the finished step; a randomized survey
            // shows its questions in any order, so any prompt not yet seen can come next
            let remaining = randomized ? prompts.filter { !seen.contains($0.id) } : Array(prompts[(index + 1)...])
            let candidates = remaining.map(\.text) + [UIText.submitted]
            let next = app.staticTexts.matching(NSPredicate(format: "label IN %@", candidates)).firstMatch
            guard next.waitForExistence(timeout: 10) else {
                XCTFail("no next step after \(seen); screen:\n\(app.debugDescription)", file: file, line: line)
                return seen
            }
            if next.label == UIText.submitted {
                return seen
            }
            index = prompts.firstIndex { $0.text == next.label }!
            let id = prompts[index].id
            seen.append(id)
            if let answer = answers[id] {
                self.answer(answer)
            }
            tapForward(file: file, line: line)
        }
        XCTFail("walked past the end without reaching \(UIText.submitted)", file: file, line: line)
        return seen
    }

    func answer(_ answer: [String: Any]) {
        switch answer["type"] as! String {
        case "choice":
            for label in answer["values"] as! [String] {
                app.staticTexts[label].tap()
            }
        case "text":
            let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
            field.tap()
            field.typeText(answer["value"] as! String)
            // the keyboard covers Next; ResearchKit puts a Done toolbar above it (also on the number pad)
            let hide = app.toolbars["Toolbar"].buttons["Done"]
            if hide.waitForExistence(timeout: 2) {
                hide.tap()
            }
        case "slider":
            app.sliders.firstMatch.adjust(toNormalizedSliderPosition: CGFloat(answer["position"] as! Double))
        default:
            fatalError("unknown answer type \(answer)")
        }
    }

    func tapForward(file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(NSPredicate(format: "label IN %@", UIText.forward)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no forward button; screen:\n\(app.debugDescription)",
                      file: file, line: line)
        button.tap()
    }

    /// Taps Done on the finished step and waits for the main screen to come back.
    func finishSurvey(file: StaticString = #filePath, line: UInt = #line) {
        let done = app.buttons[UIText.done]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "no Done button", file: file, line: line)
        done.tap()
        XCTAssertTrue(done.waitUntilGone(timeout: 10), "survey did not close", file: file, line: line)
    }

    /// Runs one scenarios.json entry end to end: open, walk, check shown/hidden, submit.
    func runScenario(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let scenario = Fixtures.scenario(name)
        let surveyKey = scenario["survey"] as! String
        launchSeeded(surveys: [surveyKey])
        openSurvey(surveyKey, file: file, line: line)
        if let label = scenario["first_step_slider_label"] as? String {
            let slider = app.sliders.firstMatch
            XCTAssertTrue(slider.waitForExistence(timeout: 10), "\(name): no slider on the first step", file: file, line: line)
            XCTAssertEqual(slider.label, label, "\(name): slider end values", file: file, line: line)
        }
        let seen = walkSurvey(surveyKey, answers: scenario["answers"] as! [String: [String: Any]], file: file, line: line)
        for id in scenario["shown"] as! [String] {
            XCTAssertTrue(seen.contains(id), "\(name): expected \(id) shown; saw \(seen)", file: file, line: line)
        }
        for id in scenario["hidden"] as! [String] {
            XCTAssertFalse(seen.contains(id), "\(name): expected \(id) hidden; saw \(seen)", file: file, line: line)
        }
        finishSurvey(file: file, line: line)
    }
}

extension XCUIElement {
    /// own name so it never clashes with XCTest's waitForNonExistence (Xcode 16+)
    func waitUntilGone(timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: self)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }
}
