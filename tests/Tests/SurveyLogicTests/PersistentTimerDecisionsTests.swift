import BeiweCore
import XCTest

// default intervals: survey 6 h, upload 1 h, device settings 30 min (StudySettings defaults)
private func due(now: Int64 = 1000, survey: Int64? = 0, upload: Int64? = 0, deviceSettings: Int64? = 0,
                 overCellular: Bool = true, onCellular: Bool = false) -> PersistentActionsDue {
    return StudyManagerLogic.persistentActionsDue(now: now, nextSurveyCheck: survey, nextUploadCheck: upload,
                                nextDeviceSettingsCheck: deviceSettings,
                                surveyIntervalSeconds: 21_600, uploadIntervalSeconds: 3600, deviceSettingsIntervalSeconds: 1800,
                                uploadOverCellular: overCellular, onCellular: onCellular)
}

class PersistentTimerDecisionsTests: XCTestCase {
    // a freshly registered study has no stored check times, so everything must run on the first tick
    func testMissingCheckTimesRunEverything() {
        let result = due(survey: nil, upload: nil, deviceSettings: nil)
        AssertTrue(result.checkForSurveys)
        AssertTrue(result.uploadNow)
        AssertTrue(result.updateDeviceSettings)
    }

    // the check is strictly after the stored time, so a tick at exactly that second waits one more tick
    func testActionsWaitUntilStrictlyAfterTheirTime() {
        let result = due(now: 1000, survey: 1000, upload: 1000, deviceSettings: 1000)
        AssertFalse(result.checkForSurveys)
        AssertFalse(result.uploadIsDue)
        AssertFalse(result.updateDeviceSettings)
    }

    // each action keeps its own schedule
    func testActionsAreDueIndependently() {
        let result = due(now: 1000, survey: 2000, upload: 500, deviceSettings: 2000)
        AssertFalse(result.checkForSurveys)
        AssertTrue(result.uploadNow)
        AssertFalse(result.updateDeviceSettings)
    }

    // participants who turned off cellular uploads must not upload while on cellular, but the schedule still advances
    func testUploadOnCellularIsSkippedWhenNotAllowed() {
        let result = due(overCellular: false, onCellular: true)
        AssertTrue(result.uploadIsDue)
        AssertFalse(result.uploadNow)
    }

    // not on cellular, so the cellular setting does not matter
    func testUploadOffCellularRunsEvenWhenCellularIsNotAllowed() {
        AssertTrue(due(overCellular: false, onCellular: false).uploadNow)
    }

    // cellular allowed in the study settings
    func testUploadOnCellularRunsWhenAllowed() {
        AssertTrue(due(overCellular: true, onCellular: true).uploadNow)
    }

    // BD26/CR8: clock set far ahead then corrected leaves stored times a year away; every action must run again
    func testFarFutureStoredTimesAreDue() {
        let farFuture: Int64 = 1000 + 365 * 86_400
        let result = due(now: 1000, survey: farFuture, upload: farFuture, deviceSettings: farFuture)
        AssertTrue(result.checkForSurveys)
        AssertTrue(result.uploadIsDue)
        AssertTrue(result.uploadNow)
        AssertTrue(result.updateDeviceSettings)
    }

    // BD26: a far-future upload time still obeys the cellular setting, only the schedule advances
    func testFarFutureUploadTimeOnBlockedCellularIsDueButNotRun() {
        let result = due(now: 1000, upload: 1000 + 86_400, overCellular: false, onCellular: true)
        AssertTrue(result.uploadIsDue)
        AssertFalse(result.uploadNow)
    }

    // BD26: a time exactly one interval ahead is what a normal run stores, so it must keep waiting
    func testStoredTimeOneIntervalAheadIsNotDue() {
        let result = due(now: 1000, survey: 1000 + 21_600, upload: 1000 + 3600, deviceSettings: 1000 + 1800)
        AssertFalse(result.checkForSurveys)
        AssertFalse(result.uploadIsDue)
        AssertFalse(result.updateDeviceSettings)
    }

    // BD26: one second beyond its own interval is far future, each action uses its own interval
    func testEachActionUsesItsOwnInterval() {
        let result = due(now: 1000, survey: 1000 + 3601, upload: 1000 + 3601, deviceSettings: 1000 + 3601)
        AssertFalse(result.checkForSurveys)
        AssertTrue(result.uploadIsDue)
        AssertTrue(result.updateDeviceSettings)
    }

    // BD26 second case: a server change from a long to a short interval applies at once, not after the old long wait
    func testShortenedIntervalMakesOldStoredTimeDue() {
        let result = StudyManagerLogic.persistentActionsDue(
            now: 1000, nextSurveyCheck: 0, nextUploadCheck: 1000 + 86_400, nextDeviceSettingsCheck: 0,
            surveyIntervalSeconds: 21_600, uploadIntervalSeconds: 3600, deviceSettingsIntervalSeconds: 1800,
            uploadOverCellular: true, onCellular: false)
        AssertTrue(result.uploadNow)
    }
}
