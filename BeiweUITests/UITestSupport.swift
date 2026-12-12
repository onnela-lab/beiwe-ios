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

    /// display-logic scenario families: each holds "surveys" and "scenarios" in the surveys.json / scenarios.json
    /// shapes (tests/ walks the same files)
    static var logicFamilies: [[String: Any]] {
        let bundle = Bundle(for: SeededSurveyTestCase.self)
        let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.filter { $0.hasPrefix("logic_") }.sorted()
            .map { json($0) as! [String: Any] }
    }

    static func survey(_ key: String) -> [String: Any] {
        let tables = [json("surveys") as! [String: Any]] + logicFamilies.map { $0["surveys"] as! [String: Any] }
        guard let s = tables.lazy.compactMap({ $0[key] as? [String: Any] }).first else {
            fatalError("no survey '\(key)' in surveys.json or logic_*.json")
        }
        return s
    }

    static func scenario(_ key: String) -> [String: Any] {
        let tables = [json("scenarios") as! [String: Any]] + logicFamilies.map { $0["scenarios"] as! [String: Any] }
        guard let s = tables.lazy.compactMap({ $0[key] as? [String: Any] }).first else {
            fatalError("no scenario '\(key)' in scenarios.json or logic_*.json")
        }
        return s
    }

    /// Private half of the UI-test-only key pair whose public half is study_settings.json client_public_key.
    static var uitestOnlyPrivateKeyBase64: String {
        (json("uitest_only_rsa_private_key") as! [String: Any])["private_key_pkcs1_der_base64"] as! String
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
    static let skip = "Skip"  // ResearchKit BUTTON_SKIP
    static let back = "Back"  // ResearchKit AX_BUTTON_BACK
}

extension XCUIElement {
    /// waitForExistence polls once per second, so it costs about 1 s even when the element is already there;
    /// this returns at once in that case and waits only when the element is missing.
    func appears(timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }
}

class SeededSurveyTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // debug builds keep the screen on with this, so a real test phone never auto-locks mid-run
        app.launchEnvironment["BEIWE_KEEP_SCREEN_ON"] = "1"
        // debug builds turn UIView animations off with this, so the runner waits less for the app to idle
        app.launchEnvironment["BEIWE_UITEST_NO_ANIMATIONS"] = "1"
        // dev-only strip + QR: forwarded from the runner env (uij/un8) only when set, default suites are unchanged
        for key in ["BEIWE_TEST_INDICATOR", "BEIWE_TEST_JOB"] {
            if let value = ProcessInfo.processInfo.environment[key] { app.launchEnvironment[key] = value }
        }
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
    /// otherwise only gets from a push notification. deviceSettings override study_settings.json's device_settings;
    /// studyFields are extra Study keys (e.g. clinicianPhoneNumber, set at registration). notificationIds: survey key
    /// -> the notification id a push notification would have left on its ActiveSurvey (mostRecentNotificationUUIDs).
    /// animations: true keeps UIView animations on. With them off, iOS 15/16 finishes a short interactive back
    /// swipe instead of cancelling it (iOS 26 still cancels), so a cancelled-swipe test needs them on. uij/un8 inject
    /// the flag "1" into the app environment, so animations: true sets "0" explicitly, not just leaves it unset.
    func launchSeeded(surveys keys: [String], activeSurveyKeys: [String] = [], deviceSettings: [String: Any] = [:],
                      studyFields: [String: Any] = [:], notificationIds: [String: String] = [:],
                      animations: Bool = false) {
        if animations { app.launchEnvironment["BEIWE_UITEST_NO_ANIMATIONS"] = "0" }
        var active: [String: Any] = [:]
        for key in activeSurveyKeys {
            let s = Fixtures.survey(key)
            var entry: [String: Any] = ["survey": s, "is_complete": false]
            entry["mostRecentSurveyNotificationUUID"] = notificationIds[key]
            active[s["_id"] as! String] = entry
        }
        var settings = Fixtures.json("study_settings") as! [String: Any]
        settings["device_settings"] = (settings["device_settings"] as! [String: Any]).merging(deviceSettings) { $1 }
        let study: [String: Any] = [
            "patientId": "uitest01",
            "participantConsented": true,
            "customApiUrl": "https://127.0.0.1:9",  // refused at once: uploads and survey checks fail fast
            "studySettings": settings,
            "surveys": keys.map(Fixtures.survey),
            "active_surveys": active,
        ].merging(studyFields) { $1 }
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
        XCTAssertTrue(cell.appears(timeout: 20), "survey not on main screen: \(surveyKey)", file: file, line: line)
        cell.tap()
    }

    /// Walks the open survey to the finished step, answering as told. Returns the question ids on the final path,
    /// in order (a step left with Back is off the path, as in ResearchKit's result). script steps run first, in
    /// order: {on: id, answer: {...}} answers then taps Next, {on: id, action: "back"} taps Back; then answers
    /// drive the rest forward. An answer of type skip taps its optional "taps" labels, then Skip.
    func walkSurvey(_ surveyKey: String, answers: [String: [String: Any]], script: [[String: Any]] = [],
                    file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let survey = Fixtures.survey(surveyKey)
        let randomized = (survey["settings"] as? [String: Any])?["randomize"] as? Bool ?? false
        let prompts = Fixtures.prompts(survey)
        var seen: [String] = []
        var script = script
        var wentBack = false
        var index = -1  // position in prompts of the step on screen
        for _ in 0 ... prompts.count + 2 * script.count {
            if wentBack {
                wentBack = false
                guard app.staticTexts[prompts[index].text].appears(timeout: 10) else {
                    XCTFail("Back did not return to \(prompts[index].id); screen:\n\(app.debugDescription)", file: file, line: line)
                    return seen
                }
            } else {
                // the next step is a later prompt or the finished step; a randomized survey
                // shows its questions in any order, so any prompt not yet seen can come next
                let remaining = randomized ? prompts.filter { !seen.contains($0.id) } : Array(prompts[(index + 1)...])
                let candidates = remaining.map(\.text) + [UIText.submitted]
                let next = app.staticTexts.matching(NSPredicate(format: "label IN %@", candidates)).firstMatch
                guard waitForNextStep(next, after: index >= 0 ? prompts[index].text : nil) else {
                    XCTFail("no next step after \(seen); screen:\n\(app.debugDescription)", file: file, line: line)
                    return seen
                }
                if next.label == UIText.submitted {
                    if !script.isEmpty {
                        XCTFail("reached the end with script steps left: \(script)", file: file, line: line)
                    }
                    return seen
                }
                index = prompts.firstIndex { $0.text == next.label }!
                seen.append(prompts[index].id)
            }
            let id = prompts[index].id
            var answer = answers[id]
            if let step = script.first {
                guard step["on"] as? String == id else {
                    XCTFail("script expects \(step["on"] ?? "?") on screen, walk is on \(id)", file: file, line: line)
                    return seen
                }
                script.removeFirst()
                if step["action"] as? String == "back" {
                    tapSurveyBack(leaving: prompts[index].text, file: file, line: line)
                    seen.removeLast()
                    index = prompts.firstIndex { $0.id == seen.last }!
                    wentBack = true
                    continue
                }
                answer = step["answer"] as? [String: Any]
            }
            if let answer = answer, answer["type"] as? String == "skip" {
                for label in answer["taps"] as? [String] ?? [] {
                    app.staticTexts[label].tap()
                }
                tapSkip(file: file, line: line)
            } else {
                if let answer = answer {
                    self.answer(answer)
                }
                tapForward(file: file, line: line)
            }
        }
        XCTFail("walked past the end without reaching \(UIText.submitted)", file: file, line: line)
        return seen
    }

    /// The one tap helper for survey navigation (Next, Back, Skip, Done): waits until the button is hittable, then
    /// taps. `exists` alone is not enough: during a step change, or after the app was re-activated, the button is
    /// in the tree but a tap on it is lost ("failed to scroll to visible"). Fast path first (no wait when it is
    /// already hittable): XCTWaiter polls about once a second and every XCUI query costs seconds on the iPad.
    @discardableResult
    func tapWhenReady(_ button: XCUIElement, _ what: String, file: StaticString = #filePath,
                      line: UInt = #line) -> Bool {
        // own poll instead of an NSPredicate wait: the predicate reads `hittable` too, with the same recorded failure
        func ready() -> Bool {
            if hittableNow(button) { return true }
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                usleep(500_000)
                if hittableNow(button) { return true }
            }
            return false
        }
        guard ready() else {
            XCTFail("no hittable \(what) button (app state \(app.state.rawValue)); screen:\n\(app.debugDescription)",
                    file: file, line: line)
            return false
        }
        button.tap()
        return true
    }

    /// Waits for the next step; if it does not come and the screen is still on the step just answered, the Next
    /// tap was lost: tap once more (retapLostTap) and wait again.
    func waitForNextStep(_ next: XCUIElement, after text: String?) -> Bool {
        if next.appears(timeout: 10) { return true }
        guard let text = text, retapLostTap(forwardNavButton, "forward", stillOn: text) else { return false }
        return next.appears(timeout: 10)
    }

    /// Second tap for a tap the app never took (the screen is still on `text` after the first wait ran out):
    /// animations are off, so "still there" means lost, not slow. Logs an activity line UITRACE-RETRY (shows in the
    /// xcodebuild log; count it in repro loops, the target is 0). Runs only on the failure path, so the good path
    /// costs nothing extra. Returns whether it tapped.
    func retapLostTap(_ button: XCUIElement, _ what: String, stillOn text: String) -> Bool {
        guard app.staticTexts[text].exists, hittableNow(button) else { return false }
        XCTContext.runActivity(named: "UITRACE-RETRY \(what) tap lost on '\(text)' (app state \(app.state.rawValue))") { _ in
            button.tap()
        }
        return true
    }

    func tapSkip(file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(NSPredicate(format: "label == %@", UIText.skip)).firstMatch
        tapWhenReady(button, UIText.skip, file: file, line: line)
    }

    /// waits for the left step's text to go, so a stale page is never taken for the one Back shows
    func tapSurveyBack(leaving text: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(NSPredicate(format: "label == %@", UIText.back)).firstMatch
        guard tapWhenReady(button, "Back", file: file, line: line) else { return }
        var gone = app.staticTexts[text].waitUntilGone(timeout: 4)
        if !gone && retapLostTap(button, "Back", stillOn: text) {
            gone = app.staticTexts[text].waitUntilGone(timeout: 10)
        } else if !gone && tapBackMenuItem() {
            gone = app.staticTexts[text].waitUntilGone(timeout: 10)
        }
        XCTAssertTrue(gone, "Back did not leave '\(text)'", file: file, line: line)
    }

    /// n8 failure (mTS2): a slow Back tap became a long press, iOS shows its back-history menu (a "Back" item in
    /// a collection view) over the nav bar; the real Back button is then covered, so retapLostTap finds it not
    /// hittable and the rest of the test dies (a tap outside the menu did not close it). The menu's item is the
    /// way back (the previous step), so tap it. Returns whether a menu was there and tapped; logs UITRACE-BACKMENU
    /// (count it in repro loops, the target is 0).
    func tapBackMenuItem() -> Bool {
        let item = app.collectionViews.buttons[UIText.back]
        guard hittableNow(item) else { return false }
        XCTContext.runActivity(named: "UITRACE-BACKMENU long-press menu over Back (app state \(app.state.rawValue))") { _ in
            item.tap()
        }
        return true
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
            if hide.appears(timeout: 2) {
                hide.tap()
            }
        case "slider":
            if let value = answer["value"] as? Int {
                setSlider(app.sliders.firstMatch, value: value)
            } else {
                setSlider(app.sliders.firstMatch, position: CGFloat(answer["position"] as! Double))
            }
        default:
            fatalError("unknown answer type \(answer)")
        }
    }

    var forwardNavButton: XCUIElement {  // not forwardButton: SurveyUITests.swift has a global of that name
        app.buttons.matching(NSPredicate(format: "label IN %@", UIText.forward)).firstMatch
    }

    func tapForward(file: StaticString = #filePath, line: UInt = #line) {
        tapWhenReady(forwardNavButton, "forward", file: file, line: line)
    }

    /// Taps Done on the finished step and waits for the main screen to come back.
    func finishSurvey(file: StaticString = #filePath, line: UInt = #line) {
        let done = app.buttons[UIText.done]
        guard tapWhenReady(done, UIText.done, file: file, line: line) else { return }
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
            XCTAssertTrue(slider.appears(timeout: 10), "\(name): no slider on the first step", file: file, line: line)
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

/// Sets a ResearchKit scale slider to the step nearest `position` (0...1) and checks the value it reports.
/// An iOS 16 phone lands one step short with adjust alone (1.0 on 1..5 gives 4; simulator exact), so a short
/// result is retried half a step further, and a short maximum is dragged past the end at a few heights (the
/// element's frame covers the whole step, so the track's height is not known).
func setSlider(_ slider: XCUIElement, position: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
    func value() -> Int? { (slider.value as? String).flatMap { Int($0) } ?? (slider.value as? NSNumber)?.intValue }
    slider.adjust(toNormalizedSliderPosition: position)
    let range = slider.label.range(of: #"-?\d+ to -?\d+"#, options: .regularExpression).map {
        slider.label[$0].components(separatedBy: " to ").compactMap { Int($0) }
    } ?? []
    guard range.count == 2, range[1] > range[0] else { return }  // unknown label: keep adjust alone
    let (low, high) = (range[0], range[1])
    let steps = CGFloat(high - low)
    let target = low + Int((position * steps).rounded())
    if let v = value(), v < target, target < high {
        slider.adjust(toNormalizedSliderPosition: min(1, position + 0.5 / steps))
    }
    if target == high {  // drag the thumb (where the current value puts it) past the end, at each likely track height
        for dy in [0.2, 0.3, 0.1, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9] where value() != high {  // phone: 0.2 works
            let thumb = 0.08 + 0.84 * CGFloat((value() ?? high) - low) / steps
            let from = slider.coordinate(withNormalizedOffset: CGVector(dx: thumb, dy: dy))
            from.press(forDuration: 0.3, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 1.3, dy: dy)))
            if value() == high { print("UITEST slider max reached by drag at dy \(dy)") }
        }
    }
    print("UITEST slider target \(target) value \(String(describing: slider.value)) range \(low)..\(high)")
    if value() != target { print("UITEST slider tree:\n\(slider.debugDescription)") }
    AssertEqual(value(), target, "slider value after setting", file: file, line: line)
}

/// Sets a scale slider to `value`, placed by the end values its accessibility label carries.
func setSlider(_ slider: XCUIElement, value: Int, file: StaticString = #filePath, line: UInt = #line) {
    let range = slider.label.range(of: #"-?\d+ to -?\d+"#, options: .regularExpression).map {
        slider.label[$0].components(separatedBy: " to ").compactMap { Int($0) }
    } ?? []
    guard range.count == 2, range[1] > range[0] else {
        XCTFail("no slider range in label '\(slider.label)'", file: file, line: line)
        return
    }
    setSlider(slider, position: CGFloat(value - range[0]) / CGFloat(range[1] - range[0]), file: file, line: line)
}

/// `isHittable` on an element in the middle of a step change records the XCTest failure "Failed to determine
/// hittability ... Activation point invalid" (mTS2: seen on n8 in tapWhenReady, isTappable and the predicate wait)
/// instead of returning false. Wait for a real frame first, and swallow that one issue (non-strict: no failure
/// if it never comes) so the caller sees "not hittable yet" and waits.
func hittableNow(_ element: XCUIElement) -> Bool {
    guard element.exists else { return false }
    let frame = element.frame
    guard !frame.isEmpty, !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 else { return false }
    var result = false
    let options = XCTExpectedFailure.Options()
    options.isStrict = false
    options.issueMatcher = { $0.compactDescription.contains("determine hittability") }
    XCTExpectFailure("hittability can be undetermined during a step change", options: options) {
        result = element.isHittable
    }
    return result
}

extension XCUIElement {
    /// own name so it never clashes with XCTest's waitForNonExistence (Xcode 16+)
    func waitUntilGone(timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: self)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }
}
