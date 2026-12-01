import BeiweCore
import XCTest

class ShortenedLogPathTests: XCTestCase {
    // the usual device path: container uuid and Library/ are cut, leaving the folder and file name
    func testDeviceDataPathKeepsFolderAndFile() {
        AssertEqual(DataStorageManagerLogic.shortenedLogPath("/var/mobile/Containers/Data/Application/49ECF24B-85A4/Library/Application Support/currentdata/p_accel_1.csv"),
                    "Application Support/currentdata/p_accel_1.csv")
    }

    // a bare file name (the callers often pass only the name) comes back unchanged
    func testBareFileNameIsUnchanged() {
        AssertEqual(DataStorageManagerLogic.shortenedLogPath("p_accel_1.csv"), "p_accel_1.csv")
    }

    // a path with no Library/ only loses the container prefix
    func testPathWithoutLibraryOnlyLosesTheContainerPrefix() {
        AssertEqual(DataStorageManagerLogic.shortenedLogPath("/var/mobile/Containers/Data/Application/49ECF24B-85A4/tmp/x.csv"), "49ECF24B-85A4/tmp/x.csv")
    }

    // pinned: a second Library/ cuts the rest of the path, log text only
    func testSecondLibraryCutsTheRestOfThePath() {
        AssertEqual(DataStorageManagerLogic.shortenedLogPath("/a/Library/b/Library/c/x.csv"), "b/")
    }
}
