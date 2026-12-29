import XCTest

/// Normal participant flows (human_text/ui-usage-flows.md) that need only the seeded study: F7, F9, F11, F12, F13,
/// F22, F23 (F10 is testRequiredQuestionsShowNextOnlyOnceAnswered_GH53). Flows that need seed options, network mocks,
/// push or app-file reads come later (ui-usage-flows.md "Order of work").
final class UsageFlowUITests: SeededSurveyTestCase {

    // both call buttons on, with the numbers registration would store (Study.clinicianPhoneNumber / raPhoneNumber)
    private let callsOn: [String: Any] = [
        "call_clinician_button_enabled": true,
        "call_research_assistant_button_enabled": true,
        "call_clinician_button_text": "Call My Clinician",
    ]
    private let phoneNumbers: [String: Any] = ["clinicianPhoneNumber": "6175550100", "raPhoneNumber": "6175550101"]

    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func waitFor(_ label: String, _ message: String, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) {
        AssertTrue(app.staticTexts[label].appears(timeout: timeout),
                   "\(message); screen:\n\(app.debugDescription)", file: file, line: line)
    }

    /// the choice cell holding this answer label (ResearchKit marks the chosen one selected)
    private func choiceCell(_ label: String) -> XCUIElement {
        app.cells.containing(.staticText, identifier: label).firstMatch
    }

    private func backButton() -> XCUIElement {
        app.navigationBars.buttons["Back"]
    }

    // MARK: - F7 main screen

    // triggered (not always-available) surveys first, then always-available, each by name (getActiveSurveySorted)
    func testMainScreenListsTriggeredSurveysFirstThenAlwaysAvailableByName_F7() {
        launchSeeded(surveys: ["radio", "one_time", "basic"], activeSurveyKeys: ["one_time"])
        let order = ["one_time", "basic", "radio"].map { surveyCell($0) }
        for cell in order {
            AssertTrue(cell.appears(timeout: 20), "\(cell) not listed; screen:\n\(app.debugDescription)")
        }
        let tops = order.map { $0.frame.minY }
        AssertEqual(tops, tops.sorted(), "list order (UI One Time, UI Basic, UI Radio Logic) by y: \(tops)")
    }

    func testMainScreenShowsCallButtonWhenStudyEnablesIt_F7() {
        launchSeeded(surveys: ["basic"], deviceSettings: callsOn)
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        AssertTrue(app.buttons["Call My Clinician"].isHittable, "call button not on screen; screen:\n\(app.debugDescription)")
        AssertTrue(app.staticTexts["Have Questions?"].isHittable, "'Have Questions?' not on screen")
    }

    // user menu (top left): Change Password, Call Study Staff only when enabled, Logout; Cancel closes it
    func testUserMenuListsActionsAndCancelCloses_F7() {
        for (settings, staff) in [([String: Any](), false), (callsOn, true)] {
            launchSeeded(surveys: ["basic"], deviceSettings: settings)
            AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            AssertTrue(element("Change Password").appears(timeout: 5), "menu did not open; screen:\n\(app.debugDescription)")
            AssertTrue(element("Logout").exists, "no Logout in menu")
            AssertEqual(element("Call Study Staff").exists, staff, "Call Study Staff shown when enabled only (staff \(staff))")
            element("Cancel").tap()
            AssertTrue(element("Change Password").waitUntilGone(timeout: 5), "menu did not close")
            AssertTrue(surveyCell("basic").isHittable, "main screen not back after Cancel")
            app.terminate()
        }
    }

    // MARK: - F9 go back and change an answer

    // display logic follows the changed answer: Bravo shows r-bravo; back, Alpha shows r-notbravo instead
    func testGoingBackAndChangingAnswerChangesNextQuestion_F9() {
        launchSeeded(surveys: ["radio"])
        openSurvey("radio")
        waitFor("Pick a letter", "first question not shown")
        answer(["type": "choice", "values": ["Bravo"]])
        tapForward()
        waitFor("Shown when Bravo was picked", "Bravo page not shown")
        AssertTrue(backButton().appears(timeout: 5), "no Back button; screen:\n\(app.debugDescription)")
        backButton().tap()
        waitFor("Pick a letter", "Back did not return to the question")
        answer(["type": "choice", "values": ["Alpha"]])
        tapForward()
        waitFor("Shown when Bravo was not picked", "changed answer did not change the next question")
        AssertFalse(app.staticTexts["Shown when Bravo was picked"].exists, "Bravo page still shown after the change")
        tapForward()
        waitFor("End of radio logic survey.", "no end page")
        tapForward()
        waitFor(UIText.submitted, "not submitted")
        finishSurvey()
    }

    // MARK: - F11 leave a survey and come back

    // Cancel half way: the survey stays listed; reopening resumes on the page left, with the answer kept
    // (didFinishWith saves restorationData to ActiveSurvey.rkAnswers)
    func testCancelHalfWayResumesWhereLeftWithAnswerKept_F11() {
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openSurvey("resume")
        waitFor("Resume: pick a colour", "first question not shown")
        answer(["type": "choice", "values": ["Blue"]])
        tapForward()
        waitFor("Resume: second page", "second page not shown")
        let cancel = app.buttons["Cancel"]
        AssertTrue(cancel.appears(timeout: 5), "no Cancel button")
        cancel.tap()
        AssertTrue(cancel.waitUntilGone(timeout: 10), "survey did not close")
        openSurvey("resume")
        waitFor("Resume: second page", "reopened survey not on the page left")
        AssertTrue(backButton().appears(timeout: 5), "no Back button")
        backButton().tap()
        waitFor("Resume: pick a colour", "Back did not reach the first question")
        AssertTrue(choiceCell("Blue").isSelected, "answer lost on reopen; screen:\n\(app.debugDescription)")
        AssertFalse(choiceCell("Red").isSelected, "other answer chosen")
        tapForward()
        waitFor("Resume: second page", "no second page")
        tapForward()
        waitFor("End of resume survey.", "no end page")
        tapForward()
        waitFor(UIText.submitted, "not submitted")
        finishSurvey()
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "one-time survey still listed after submit")
    }

    // MARK: - F12 always-available survey twice

    // second run starts fresh: nothing chosen, and display logic uses the new answer, not the first run's
    func testAlwaysAvailableSurveyTwiceStartsFreshAndStaysListed_F12() {
        launchSeeded(surveys: ["radio"])
        for (pick, page) in [("Alpha", "Shown when Bravo was not picked"), ("Bravo", "Shown when Bravo was picked")] {
            openSurvey("radio")
            waitFor("Pick a letter", "\(pick) run: first question not shown")
            AssertFalse(choiceCell("Alpha").isSelected, "\(pick) run: answer from the first run still chosen")
            answer(["type": "choice", "values": [pick]])
            AssertTrue(choiceCell(pick).isSelected, "\(pick) run: chosen cell not reported selected (probe broken)")
            tapForward()
            waitFor(page, "\(pick) run: display logic did not follow this run's answer")
            tapForward()
            waitFor("End of radio logic survey.", "\(pick) run: no end page")
            tapForward()
            waitFor(UIText.submitted, "\(pick) run: not submitted")
            finishSurvey()
            AssertTrue(surveyCell("radio").appears(timeout: 10), "\(pick) run: survey left the list")
        }
    }

    // MARK: - F13 audio survey

    // Record, Stop, Play, Save: the one-time audio survey leaves the list (file check: sim files tier, BD4)
    func testAudioSurveyRecordPlaySaveLeavesList_F13() {
        launchSeeded(surveys: ["audio_one_time"], activeSurveyKeys: ["audio_one_time"])
        openSurvey("audio_one_time")
        waitFor("Say a few words for the UI test.", "audio prompt not shown")
        let main = app.buttons.matching(NSPredicate(format: "label IN %@", ["Record", "Stop", "Play"])).firstMatch
        AssertTrue(app.buttons["Record"].appears(timeout: 5), "no Record button; screen:\n\(app.debugDescription)")
        app.buttons["Record"].tap()  // the microphone alert (phone, first install) is answered by the monitor here
        AssertTrue(app.buttons["Stop"].appears(timeout: 10), "recording did not start; screen:\n\(app.debugDescription)")
        sleep(2)
        app.buttons["Stop"].tap()
        AssertTrue(app.buttons["Play"].appears(timeout: 10), "no Play after Stop; screen:\n\(app.debugDescription)")
        AssertTrue(app.buttons["Save"].isHittable, "no Save after recording")
        AssertTrue(app.buttons["re-record"].isHittable, "no re-record after recording")
        // Play then Stop (sim: a 2 s recording never reported the end of playback within 15 s, 2026-11-21)
        app.buttons["Play"].tap()
        AssertTrue(app.buttons["Stop"].appears(timeout: 5), "playback did not start (button: \(main.label))")
        app.buttons["Stop"].tap()
        AssertTrue(app.buttons["Play"].appears(timeout: 5), "no Play after stopping playback")
        app.buttons["Save"].tap()
        AssertTrue(app.buttons["Save"].waitUntilGone(timeout: 15), "audio screen did not close after Save")
        AssertTrue(surveyCell("audio_one_time").waitUntilGone(timeout: 10), "audio survey still listed after Save")
    }

    // MARK: - F22 call clinician / study staff

    // phone: a Confirm alert, Cancel returns without calling. Simulator: no tel handler (canOpenTel false), so the
    // button does nothing; pins that
    func testCallClinicianAsksToConfirmAndCancelReturns_F22() {
        launchSeeded(surveys: ["basic"], deviceSettings: callsOn, studyFields: phoneNumbers)
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        app.buttons["Call My Clinician"].tap()
        confirmCallThenCancel("clinician")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        AssertTrue(element("Call Study Staff").appears(timeout: 5), "no Call Study Staff in menu")
        element("Call Study Staff").tap()
        confirmCallThenCancel("study staff")
    }

    private func confirmCallThenCancel(_ who: String, file: StaticString = #filePath, line: UInt = #line) {
        let alert = app.alerts["Confirm"]
        #if targetEnvironment(simulator)
        AssertFalse(alert.appears(timeout: 3), "\(who): simulator showed a call alert", file: file, line: line)
        #else
        AssertTrue(alert.appears(timeout: 5), "\(who): no Confirm alert; screen:\n\(app.debugDescription)",
                   file: file, line: line)
        AssertTrue(alert.staticTexts["Are you sure you wish to place a call now?"].exists, "\(who): alert text",
                   file: file, line: line)
        alert.buttons["Cancel"].tap()
        AssertTrue(alert.waitUntilGone(timeout: 5), "\(who): alert did not close", file: file, line: line)
        #endif
        AssertTrue(surveyCell("basic").appears(timeout: 5) && surveyCell("basic").isHittable,
                   "\(who): main screen not back", file: file, line: line)
    }

    // MARK: - BS1 consent discard

    // BS1 / mBD22: Cancel > discard on the consent screen runs leaveStudy -> purgeStudies; it crashed on a nil
    // document in Recline._purge (queryAll gave every study twice). Now: app stays up, registration shows
    func testDiscardConsentLeavesStudyAndShowsRegistration_BS1() {
        launchSeeded(surveys: [], studyFields: ["participantConsented": false])
        // the app's strings relabel ResearchKit's nav bar Cancel as "Leave Study"
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Leave Study", "Cancel"])).firstMatch
        AssertTrue(cancel.appears(timeout: 20), "consent screen has no Cancel button; screen:\n\(app.debugDescription)")
        cancel.tap()
        // ResearchKit's sheet: "Discard Results" when saveable, else "End Task" (BUTTON_OPTION_*), maybe relabelled
        let discard = app.sheets.buttons.matching(NSPredicate(format: "label != 'Cancel'")).firstMatch
        AssertTrue(discard.appears(timeout: 10), "no discard button in the cancel sheet; screen:\n\(app.debugDescription)")
        discard.tap()
        AssertTrue(app.buttons["Register"].appears(timeout: 20),
                   "registration screen not shown after discard (app crashed?); screen:\n\(app.debugDescription)")
        AssertTrue(app.state == .runningForeground, "app not running after discard")
    }

    // MARK: - consent review: Disagree

    // Disagree used to finish onboarding as consented. Now: it asks, and "Leave Study" goes back to registration
    func testDisagreeOnConsentReviewDoesNotJoinTheStudy() {
        openConsentReview()
        app.buttons["Disagree"].tap()
        let leave = app.alerts.buttons["Leave Study"]
        AssertTrue(leave.appears(timeout: 10), "Disagree did not ask to leave; screen:\n\(app.debugDescription)")
        leave.tap()
        AssertTrue(app.buttons["Register"].appears(timeout: 20), "registration screen not shown; screen:\n\(app.debugDescription)")
    }

    // Cancel stays on the review page, and Agree still joins the study from there
    func testAgreeAfterCancelledDisagreeJoinsTheStudy() {
        openConsentReview()
        app.buttons["Disagree"].tap()
        AssertTrue(app.alerts.buttons["Cancel"].appears(timeout: 10), "Disagree did not ask; screen:\n\(app.debugDescription)")
        app.alerts.buttons["Cancel"].tap()
        AssertTrue(app.buttons["Agree"].appears(timeout: 10), "review page is gone; screen:\n\(app.debugDescription)")
        app.buttons["Agree"].tap()
        AssertTrue(app.alerts.buttons["Agree"].appears(timeout: 10), "no Agree confirmation; screen:\n\(app.debugDescription)")
        app.alerts.buttons["Agree"].tap()
        // the seeded study is not logged in, so joining ends at the login screen
        AssertTrue(app.buttons["Login"].appears(timeout: 20), "login screen not shown; screen:\n\(app.debugDescription)")
        AssertTrue(!app.buttons["Register"].exists, "Agree left the study")
    }

    /// Walks the permission pages and the consent pages up to the review page.
    private func openConsentReview(file: StaticString = #filePath, line: UInt = #line) {
        launchSeeded(surveys: [], deviceSettings: ["consent_sections": ["privacy": ["text": "Example privacy text.", "more": ""]]],
                     studyFields: ["participantConsented": false])
        let prompts = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts
        for _ in 0 ..< 30 {
            sleep(1)  // a tap while ResearchKit slides the next page in is lost
            if prompts.firstMatch.exists {
                ["Change to Always Allow", "Allow While Using App", "Allow"].lazy.map { prompts.buttons[$0] }.first { $0.exists }?.tap()
                continue
            }
            if app.buttons["Disagree"].exists { return }
            ["Permissions", "Continue", "Get Started", "Next"].lazy.map { self.app.buttons[$0].firstMatch }
                .first { $0.exists && $0.isHittable }?.tap()
        }
        XCTFail("no consent review page; screen:\n\(app.debugDescription)", file: file, line: line)
    }

    // MARK: - F23 background and foreground

    // home button with a survey open, back again: same page, and the earlier answer still drives the logic
    func testBackgroundAndForegroundKeepsOpenSurvey_F23() {
        launchSeeded(surveys: ["radio"])
        openSurvey("radio")
        waitFor("Pick a letter", "first question not shown")
        answer(["type": "choice", "values": ["Bravo"]])
        tapForward()
        waitFor("Shown when Bravo was picked", "Bravo page not shown")
        XCUIDevice.shared.press(.home)
        AssertTrue(app.wait(for: .runningBackground, timeout: 10), "app did not go to the background")
        sleep(3)
        app.activate()
        AssertTrue(app.wait(for: .runningForeground, timeout: 10), "app did not come back")
        // raw wait: right after activate the old page still exists, an instant return taps before the app is live
        AssertTrue(app.staticTexts["Shown when Bravo was picked"].waitForExistence(timeout: 10),
                   "open survey page lost after background; screen:\n\(app.debugDescription)")
        tapForward()
        waitFor("End of radio logic survey.", "no end page after background")
        tapForward()
        waitFor(UIText.submitted, "not submitted after background")
        finishSurvey()
        AssertTrue(surveyCell("radio").appears(timeout: 10), "main screen not back")
    }
}
