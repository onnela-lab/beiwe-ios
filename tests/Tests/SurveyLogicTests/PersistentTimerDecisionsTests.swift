import BeiweCore
import XCTest

private func due(now: Int64 = 1000, survey: Int64? = 0, upload: Int64? = 0, deviceSettings: Int64? = 0,
                 overCellular: Bool = true, state: NetworkState = .wifi) -> PersistentActionsDue {
    return StudyManagerLogic.persistentActionsDue(now: now, nextSurveyCheck: survey, nextUploadCheck: upload,
                                nextDeviceSettingsCheck: deviceSettings, uploadOverCellular: overCellular, networkState: state)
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

    // participants who turned off cellular uploads must not upload while on cellular
    func testUploadOnCellularIsSkippedWhenNotAllowed() {
        let result = due(overCellular: false, state: .cellular)
        AssertTrue(result.uploadIsDue)
        AssertFalse(result.uploadNow)
    }

    // real Wi-Fi, so the cellular setting does not matter
    func testUploadOnWifiRunsEvenWhenCellularIsNotAllowed() {
        AssertTrue(due(overCellular: false, state: .wifi).uploadNow)
    }

    // cellular allowed in the study settings
    func testUploadOnCellularRunsWhenAllowed() {
        AssertTrue(due(overCellular: true, state: .cellular).uploadNow)
    }

    // BD11 / D4 b: a pass skipped for the network must stay due (no schedule move, no database save), so the next tick retries it
    func testSkippedUploadPassDoesNotAdvanceTheSchedule() {
        AssertFalse(due(overCellular: false, state: .cellular).advanceUploadSchedule)
        AssertFalse(due(overCellular: true, state: .unreachable).advanceUploadSchedule)
        AssertFalse(due(overCellular: false, state: .unreachable).advanceUploadSchedule)
    }

    func testStartedUploadPassAdvancesTheSchedule() {
        AssertTrue(due(overCellular: false, state: .wifi).advanceUploadSchedule)
        AssertTrue(due(overCellular: true, state: .cellular).advanceUploadSchedule)
    }

    // not due by time: nothing to advance whatever the network is
    func testUploadNotDueNeverAdvances() {
        AssertFalse(due(now: 1000, upload: 2000, state: .wifi).advanceUploadSchedule)
        AssertFalse(due(now: 1000, upload: 2000, state: .wifi).uploadNow)
    }

    // the retry after a skipped pass: the same stored time is still due once the network is allowed
    func testSkippedPassRunsOnceTheNetworkAllowsIt() {
        AssertFalse(due(now: 1000, upload: 500, overCellular: false, state: .unreachable).uploadNow)
        AssertTrue(due(now: 1010, upload: 500, overCellular: false, state: .wifi).uploadNow)
    }

    // offline never uploads, whatever the setting says
    func testOfflineNeverUploads() {
        AssertFalse(due(overCellular: true, state: .unreachable).uploadNow)
        AssertFalse(due(overCellular: false, state: .unreachable).uploadNow)
    }
}

class UploadNetworkAllowedTests: XCTestCase {
    func testUploadRuleForAllStatesAndSettings() {
        AssertTrue(StudyManagerLogic.uploadNetworkAllowed(state: .wifi, uploadOverCellular: true))
        AssertTrue(StudyManagerLogic.uploadNetworkAllowed(state: .wifi, uploadOverCellular: false))
        AssertTrue(StudyManagerLogic.uploadNetworkAllowed(state: .cellular, uploadOverCellular: true))
        AssertFalse(StudyManagerLogic.uploadNetworkAllowed(state: .cellular, uploadOverCellular: false))
        AssertFalse(StudyManagerLogic.uploadNetworkAllowed(state: .unreachable, uploadOverCellular: true))
        AssertFalse(StudyManagerLogic.uploadNetworkAllowed(state: .unreachable, uploadOverCellular: false))
    }
}
