import BeiweCore
import XCTest

private func launchCheck(stored: Int64?, now: Int64, done: Bool = false) -> Int64? {
    return StudyManagerLogic.uploadCheckForLaunch(stored: stored, now: now, launchPassDone: done)
}

private func due(now: Int64, upload: Int64?, overCellular: Bool = true, state: NetworkState = .wifi) -> PersistentActionsDue {
    return StudyManagerLogic.persistentActionsDue(now: now, nextSurveyCheck: now + 9999, nextUploadCheck: upload,
                                nextDeviceSettingsCheck: now + 9999, uploadOverCellular: overCellular, networkState: state)
}

// BDU1: a launch from a dead state (killed, not in the background) uploads the files that wait, it does not
// wait out the stored nextUploadCheck (up to upload_data_files_frequency_seconds, default 3600 s).
class LaunchUploadCheckTests: XCTestCase {
    let now: Int64 = 1_800_000_000

    // the pass before the kill set the next check 3000 s ahead: the first tick still uploads
    func testStoredTimeInTheFutureIsDueAtLaunch() {
        let stored = launchCheck(stored: now + 3000, now: now)
        AssertTrue(due(now: now, upload: stored).uploadNow, "same second as the launch")
        AssertTrue(due(now: now + 2, upload: stored).uploadNow, "first tick, 1.5 s after the launch")
    }

    func testMissingStoredTimeIsDueAtLaunch() {
        AssertTrue(due(now: now, upload: launchCheck(stored: nil, now: now)).uploadNow)
    }

    // already past: left as it is, a launch never pushes a check later
    func testStoredTimeInThePastIsKept() {
        AssertEqual(launchCheck(stored: now - 500, now: now), now - 500)
        AssertTrue(due(now: now, upload: launchCheck(stored: now - 500, now: now)).uploadNow)
    }

    // only the first load in a process counts (later loads, e.g. after registration, keep the stored time)
    func testAfterTheLaunchLoadTheStoredTimeIsUntouched() {
        AssertEqual(launchCheck(stored: now + 3000, now: now, done: true), now + 3000)
        AssertEqual(launchCheck(stored: nil, now: now, done: true), nil)
        AssertFalse(due(now: now + 10, upload: launchCheck(stored: now + 3000, now: now + 10, done: true)).uploadNow)
    }

    // blocked network (BD31 unchanged): nothing runs, the schedule does not move, the next tick retries
    func testBlockedPassStaysDueOnTheNextTick() {
        let stored = launchCheck(stored: now + 3000, now: now)
        let blocked = due(now: now + 2, upload: stored, overCellular: false, state: .cellular)
        AssertFalse(blocked.uploadNow)
        AssertFalse(blocked.advanceUploadSchedule)
        let offline = due(now: now + 2, upload: stored, state: .unreachable)
        AssertFalse(offline.uploadNow)
        AssertFalse(offline.advanceUploadSchedule)
        // the schedule value is unchanged by the skipped passes, so the retry is due
        AssertTrue(due(now: now + 12, upload: stored, overCellular: false, state: .wifi).uploadNow)
    }

    // after the launch pass the normal interval applies: next pass one frequency later, ticks in between do nothing
    func testAfterTheLaunchPassTheNormalIntervalApplies() {
        let afterPass = StudyManagerLogic.nextPersistentCheckTime(now: Date(timeIntervalSince1970: Double(now + 2)), intervalSeconds: 3600)
        AssertEqual(afterPass, now + 3602)
        AssertFalse(due(now: now + 12, upload: afterPass).uploadNow, "second tick of the same process")
        AssertFalse(due(now: now + 3602, upload: afterPass).uploadNow, "strictly after the stored time")
        AssertTrue(due(now: now + 3603, upload: afterPass).uploadNow)
    }
}
