import BeiweCore
import XCTest

private func due(now: Int64 = 1000, survey: Int64? = 0, upload: Int64? = 0, deviceSettings: Int64? = 0,
                 overCellular: Bool = true, onCellular: Bool = false) -> PersistentActionsDue {
    return StudyManagerLogic.persistentActionsDue(now: now, nextSurveyCheck: survey, nextUploadCheck: upload,
                                nextDeviceSettingsCheck: deviceSettings, uploadOverCellular: overCellular, onCellular: onCellular)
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
}
