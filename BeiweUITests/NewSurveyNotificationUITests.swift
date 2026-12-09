import XCTest

/// New survey push notifications on the simulator (ws3 P tier), sent through uij's broker (SimPushNotification).
/// Delivery path without app hooks (probe UL1-t6): an alert push notification while the app is in the background,
/// read back at foreground (applicationWillEnterForeground -> getDeliveredNotifications). Seeded studies have no
/// Firebase, so the notification-center delegate is never set; content-available did not reach the app.

private func surveyId(_ key: String) -> String {
    Fixtures.survey(key)["_id"] as! String
}

/// The backend's survey push notification shape (AppDelegate.handleSurveyNotification), as an alert.
private func newSurveyPayload(_ key: String, sentTime: String = "2026-11-21T10:00:00",
                              uuid: String = "uitest-notification") -> [String: Any] {
    let id = surveyId(key)
    return ["aps": ["alert": ["title": "New survey", "body": "UI test"]], "survey_ids": "[\"\(id)\"]",
            "survey_uuids_dict": "{\"\(id)\": [\"\(uuid)\"]}", "sent_time": sentTime]
}

/// A push that carries a survey list standing in for a successful survey download (debug-only seam, see
/// AppDelegate.handleSurveyNotification): no survey ids, so nothing is activated, the refresh after it sees the change.
private func downloadedSurveysPayload(_ surveys: [[String: Any]], sentTime: String = "2026-11-21T10:00:00") -> [String: Any] {
    let json = String(data: try! JSONSerialization.data(withJSONObject: surveys), encoding: .utf8)!
    return ["aps": ["alert": ["title": "Survey change", "body": "UI test"]], "uitest_surveys_json": json, "sent_time": sentTime]
}

/// the "resume" survey with its first question text changed (a content change)
private func resumeWithNewQuestionText() -> [String: Any] {
    var survey = Fixtures.survey("resume")
    var content = survey["content"] as! [[String: Any]]
    content[0]["question_text"] = "Resume: pick a shade"
    survey["content"] = content
    return survey
}

final class NewSurveyNotificationUITests: SeededSurveyTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("push notifications need simctl: simulator only")
        #endif
        try XCTSkipUnless(SimPushNotification.available, "no push notification broker: run through uij")
    }

    /// Notification permission is asked only in consent (ConsentManager WaitForPermissions): walk the seeded app
    /// through its permission steps once; later launches find it granted and skip them.
    private func grantNotificationPermission() {
        launchSeeded(surveys: [], studyFields: ["participantConsented": false])
        if app.buttons["Permissions"].appears(timeout: 10) {
            app.buttons["Permissions"].tap()
            if app.buttons["Continue"].appears(timeout: 10) {
                app.buttons["Continue"].tap()
            }
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
            if allow.appears(timeout: 15) {
                allow.tap()
            }
        }
        app.terminate()
    }

    /// Sends the new survey push notification while the app is in the background, then brings the app back.
    private func deliverInBackground(_ payload: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        deliverInBackground([payload], file: file, line: line)
    }

    /// Several notifications in one background stretch: they all sit in the notification center when the app returns.
    private func deliverInBackground(_ payloads: [[String: Any]], file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.press(.home)
        sleep(2)
        for payload in payloads {
            AssertEqual(SimPushNotification.send(payload), "rc=0", "push notification broker", file: file, line: line)
        }
        sleep(3)
        app.activate()
    }

    /// Opens the listed "resume" survey, answers page 1 and stops on page 2.
    private func openResumeToSecondPage() {
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a colour"].appears(timeout: 10), "first page not shown")
        answer(["type": "choice", "values": ["Red"]])
        tapForward()
        AssertTrue(app.staticTexts["Resume: second page"].appears(timeout: 10), "second page not shown")
    }

    /// From page 2 of "resume": forward to the end, submit, back to the main screen.
    private func finishResumeFromSecondPage() {
        tapForward()
        AssertTrue(app.staticTexts["End of resume survey."].appears(timeout: 10), "end page not shown")
        tapForward()
        AssertTrue(app.staticTexts[UIText.submitted].appears(timeout: 10), "no submitted page")
        finishSurvey()
    }

    // the basic new-survey path: a push notification for a known survey puts it on the main screen, also when the
    // survey download fails (activate_surveys runs after any download_surveys result)
    func testNewSurveyNotificationListsSurvey() {
        grantNotificationPermission()
        launchSeeded(surveys: ["basic", "one_time"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        AssertFalse(surveyCell("one_time").exists, "one_time listed before its notification")
        deliverInBackground(newSurveyPayload("one_time"))
        AssertTrue(surveyCell("one_time").appears(timeout: 20), "survey not listed after its notification")
    }

    // BS3 (fixed): a sent_time inside a DST spring-forward gap crashed the app (force-unwrapped date parse)
    func testNewSurveyNotificationWithDstGapSentTimeListsSurvey_BS3() {
        grantNotificationPermission()
        app.launchEnvironment["TZ"] = "America/New_York"  // 02:30 on 2026-03-08 does not exist there
        launchSeeded(surveys: ["basic", "one_time"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        deliverInBackground(newSurveyPayload("one_time", sentTime: "2026-03-08T02:30:00"))
        AssertTrue(surveyCell("one_time").appears(timeout: 20), "survey not listed (app state \(app.state.rawValue))")
        AssertEqual(app.state, .runningForeground, "app not running after the notification")
    }

    // BS6 (fixed, conflict rule SR1): a new notification for the survey that is open keeps it as it is (answers, the
    // same ActiveSurvey), so finishing the open one removes the survey from the list
    func testNewSurveyNotificationWhileSurveyOpenKeepsIt_BS6() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a colour"].appears(timeout: 10), "first page not shown")
        answer(["type": "choice", "values": ["Red"]])
        tapForward()
        AssertTrue(app.staticTexts["Resume: second page"].appears(timeout: 10), "second page not shown")

        deliverInBackground(newSurveyPayload("resume"))
        // raw wait: right after activate the old page still exists, an instant return taps before the app is live
        AssertTrue(app.staticTexts["Resume: second page"].waitForExistence(timeout: 10),
                   "open survey left its page after the notification; screen:\n\(app.debugDescription)")
        tapForward()
        AssertTrue(app.staticTexts["End of resume survey."].appears(timeout: 10), "end page not shown")
        tapForward()
        AssertTrue(app.staticTexts[UIText.submitted].appears(timeout: 10), "no submitted page")
        finishSurvey()
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "finished one-time survey still listed")
    }

    // SR6: listed, never opened, a push with a new uuid: still listed, opens at the first page
    func testNewUuidForUnstartedSurveyKeepsItListedFresh_BS6() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        AssertTrue(surveyCell("resume").appears(timeout: 20), "seeded survey not listed")
        deliverInBackground(newSurveyPayload("resume", uuid: "uitest-new-unstarted"))
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a colour"].appears(timeout: 10), "unstarted survey not on its first page")
    }

    // SR2: part-answered and left (saved, not open), a push with a new uuid clears the saved state: first page, no answer
    func testNewUuidForSavedSurveyReopensAtFirstPage_SR2() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openResumeToSecondPage()
        let cancel = app.buttons["Cancel"]
        AssertTrue(cancel.appears(timeout: 5), "no Cancel button")
        cancel.tap()
        AssertTrue(cancel.waitUntilGone(timeout: 10), "survey did not close")

        deliverInBackground(newSurveyPayload("resume", uuid: "uitest-new-saved"))
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a colour"].appears(timeout: 10),
                   "saved survey did not reopen at the first page; screen:\n\(app.debugDescription)")
        AssertFalse(app.staticTexts["Resume: second page"].exists, "saved page survived the new push")
    }

    // CR2: submitted, then a push with a new uuid lists it again, fresh
    func testNewUuidForSubmittedSurveyListsItAgain_CR2() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openResumeToSecondPage()
        finishResumeFromSecondPage()
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "submitted survey still listed")

        deliverInBackground(newSurveyPayload("resume", uuid: "uitest-new-after-submit"))
        AssertTrue(surveyCell("resume").appears(timeout: 20), "new event did not list the submitted survey again")
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a colour"].appears(timeout: 10), "relisted survey not on its first page")
    }

    // BD23: the same push (same notification uuid) a second time must not replace the survey that is part-answered
    // on screen, so finishing it leaves nothing listed. Without the applied-id record the repeat replaced the
    // ActiveSurvey and the finished survey stayed on the main screen (see the BS6 test for that open-survey case).
    func testSamePushTwiceKeepsPartAnsweredSurvey_BD23() {
        grantNotificationPermission()
        launchSeeded(surveys: ["basic", "resume"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        AssertFalse(surveyCell("resume").exists, "survey listed before its notification")
        deliverInBackground(newSurveyPayload("resume"))
        AssertTrue(surveyCell("resume").appears(timeout: 20), "survey not listed after its notification")
        openResumeToSecondPage()

        deliverInBackground(newSurveyPayload("resume"))  // same uuid again
        AssertTrue(app.staticTexts["Resume: second page"].waitForExistence(timeout: 10),
                   "open survey left its page after the repeat; screen:\n\(app.debugDescription)")
        finishResumeFromSecondPage()
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "repeat push replaced the ActiveSurvey: survey still listed")
    }

    // BD23/BD24: a resend after the survey was submitted must not offer it again. The resent push comes with a
    // control push for another survey in the same backlog: when that one is listed the backlog was handled.
    func testResendAfterSubmitDoesNotOfferSurveyAgain_BD23() {
        grantNotificationPermission()
        launchSeeded(surveys: ["basic", "resume", "one_time"])
        AssertTrue(surveyCell("basic").appears(timeout: 20), "main screen did not load")
        deliverInBackground(newSurveyPayload("resume"))
        AssertTrue(surveyCell("resume").appears(timeout: 20), "survey not listed after its notification")
        openResumeToSecondPage()
        finishResumeFromSecondPage()
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "submitted survey still listed")

        deliverInBackground([newSurveyPayload("resume", sentTime: "2026-11-21T10:00:01"),
                             newSurveyPayload("one_time", sentTime: "2026-11-21T10:00:02", uuid: "uitest-control")])
        AssertTrue(surveyCell("one_time").appears(timeout: 20), "control survey not listed: backlog not handled")
        sleep(2)
        AssertFalse(surveyCell("resume").exists, "resent push offered the submitted survey again")
    }

    // SR3 (BS6 part 2): the survey definition changes while the survey is open: it closes, one dialog says why, the
    // button stays and opens the new version at its first page (CR3: saved state cleared)
    func testContentChangeWhileSurveyOpenClosesItWithDialog_SR3() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openResumeToSecondPage()

        deliverInBackground(downloadedSurveysPayload([resumeWithNewQuestionText()]))
        let dialog = app.alerts.firstMatch
        AssertTrue(dialog.waitForExistence(timeout: 20), "no dialog after the content change; screen:\n\(app.debugDescription)")
        AssertTrue(dialog.staticTexts["This study has made a change to the survey you are taking, we apologize but you will need to restart this survey."].exists,
                   "dialog text differs; screen:\n\(dialog.debugDescription)")
        dialog.buttons["OK"].tap()
        AssertTrue(dialog.waitUntilGone(timeout: 10), "dialog still shown after OK")
        AssertFalse(app.staticTexts["Resume: second page"].exists, "survey page still on screen after the force close")
        AssertTrue(app.alerts.count == 0, "a second dialog appeared")

        AssertTrue(surveyCell("resume").appears(timeout: 10), "button gone after the content change")
        openSurvey("resume")
        AssertTrue(app.staticTexts["Resume: pick a shade"].appears(timeout: 10), "button did not open the new version")
        AssertFalse(app.staticTexts["Resume: second page"].exists, "old answers survived the content change")
    }

    // CR3: a change that is not content (timings) while the survey is open changes nothing on screen
    func testTimingsChangeWhileSurveyOpenKeepsItOpen_CR3() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume"], activeSurveyKeys: ["resume"])
        openResumeToSecondPage()

        var survey = Fixtures.survey("resume")
        survey["timings"] = [[0, 3600], [], [], [], [], [], []]
        deliverInBackground(downloadedSurveysPayload([survey]))
        AssertTrue(app.staticTexts["Resume: second page"].waitForExistence(timeout: 10),
                   "open survey left its page after a timings-only change; screen:\n\(app.debugDescription)")
        sleep(3)
        AssertTrue(app.alerts.count == 0, "dialog shown for a timings-only change")
        AssertTrue(app.staticTexts["Resume: second page"].exists, "open survey closed after a timings-only change")
    }

    // CR4: the survey is deleted from the study while open: it closes, the removal dialog shows, the button is gone
    func testDeletedSurveyWhileOpenClosesItWithRemovalDialog_CR4() {
        grantNotificationPermission()
        launchSeeded(surveys: ["resume", "basic"], activeSurveyKeys: ["resume", "basic"])
        openResumeToSecondPage()

        deliverInBackground(downloadedSurveysPayload([Fixtures.survey("basic")]))
        let dialog = app.alerts.firstMatch
        AssertTrue(dialog.waitForExistence(timeout: 20), "no dialog after the removal; screen:\n\(app.debugDescription)")
        AssertTrue(dialog.staticTexts["This survey has been removed by the study."].exists,
                   "dialog text differs; screen:\n\(dialog.debugDescription)")
        dialog.buttons["OK"].tap()
        AssertTrue(dialog.waitUntilGone(timeout: 10), "dialog still shown after OK")
        AssertTrue(surveyCell("resume").waitUntilGone(timeout: 10), "removed survey still listed")
        AssertTrue(surveyCell("basic").exists, "other survey disappeared")
    }
}
