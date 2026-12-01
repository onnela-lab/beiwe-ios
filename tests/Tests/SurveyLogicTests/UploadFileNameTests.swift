import BeiweCore
import XCTest

private func isUpload(_ name: String) -> Bool {
    return DataStorageManagerLogic.isUploadFileName(name, dataFileSuffix: ".csv")
}

class UploadFileNameTests: XCTestCase {
    // data streams are csv files and must upload
    func testCsvDataFileIsUploaded() {
        AssertTrue(isUpload("patient_accel_1700000000000.csv"))
    }

    // audio survey answers are recorded as mp4 or wav and upload like data files
    func testAudioRecordingsAreUploaded() {
        AssertTrue(isUpload("patient_audio_1.mp4"))
        AssertTrue(isUpload("patient_audio_1.wav"))
    }

    // unfinished writes and stray files must stay behind
    func testOtherFilesAreNotUploaded() {
        AssertFalse(isUpload("patient_accel_1.csv.tmp"))
        AssertFalse(isUpload(".DS_Store"))
        AssertFalse(isUpload("notes.txt"))
        AssertFalse(isUpload(""))
    }

    // pinned: the suffix match is case sensitive, so an upper case extension is not uploaded
    func testSuffixMatchIsCaseSensitive() {
        AssertFalse(isUpload("patient_audio_1.WAV"))
        AssertFalse(isUpload("patient_accel_1.CSV"))
    }

    // the data suffix is a parameter, the app passes its own constant
    func testDataSuffixComesFromTheCaller() {
        AssertTrue(DataStorageManagerLogic.isUploadFileName("a.dat", dataFileSuffix: ".dat"))
        AssertFalse(DataStorageManagerLogic.isUploadFileName("a.csv", dataFileSuffix: ".dat"))
    }
}
